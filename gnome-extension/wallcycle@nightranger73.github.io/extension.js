import GLib from 'gi://GLib';
import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import {Workspace} from 'resource:///org/gnome/shell/ui/workspace.js';

const WALLCYCLE_APP_ID = 'wallcycle-gl-bg';
const WALLCYCLE_TITLE = 'WallCycle-GL-Background';

function isWallCycleWindow(metaWindow) {
    if (!metaWindow)
        return false;
    try {
        const wmClass = metaWindow.get_wm_class?.() ?? '';
        const wmInstance = metaWindow.get_wm_class_instance?.() ?? '';
        const title = metaWindow.get_title?.() ?? '';
        return wmClass === WALLCYCLE_APP_ID ||
            wmInstance === WALLCYCLE_APP_ID ||
            title === WALLCYCLE_TITLE;
    } catch {
        return false;
    }
}

export default class WallCycleBackgroundExtension extends Extension {
    enable() {
        this._signals = [];
        this._watchSignals = new Map();
        this._trackedActors = new Map();

        const self = this;
        this._origIsOverviewWindow = Workspace.prototype._isOverviewWindow;
        Workspace.prototype._isOverviewWindow = function (win) {
            const metaWin = win?.metaWindow ?? win;
            if (isWallCycleWindow(metaWin))
                return false;
            return self._origIsOverviewWindow.call(this, win);
        };

        this._connect(global.display, 'window-created', (_display, metaWindow) => {
            this._watchWindow(metaWindow);
        });

        this._connect(global.window_manager, 'map', (_wm, actor) => {
            const metaWindow = actor?.get_meta_window?.();
            if (isWallCycleWindow(metaWindow))
                this._attachActor(actor, metaWindow);
        });

        this._connect(global.display, 'restacked', () => {
            for (const actor of this._trackedActors.keys())
                this._scheduleSync(actor);
        });

        this._connect(global.display, 'notify::focus-window', () => {
            const focused = global.display?.focus_window;
            if (!isWallCycleWindow(focused))
                return;
            for (const [actor, entry] of this._trackedActors.entries()) {
                if (entry.metaWindow === focused)
                    this._scheduleSync(actor);
            }
        });

        this._connect(Main.layoutManager, 'monitors-changed', () => {
            for (const actor of this._trackedActors.keys())
                this._scheduleSync(actor);
        });

        this._connect(Main.overview, 'hidden', () => {
            for (const actor of this._trackedActors.keys())
                this._scheduleSync(actor);
        });

        this._connect(global.workspace_manager, 'active-workspace-changed', () => {
            for (const actor of this._trackedActors.keys())
                this._scheduleSync(actor);
        });

        const windowActors = global.compositor?.get_window_actors?.() ??
            global.get_window_actors?.() ?? [];
        for (const actor of windowActors) {
            const metaWindow = actor?.get_meta_window?.();
            if (isWallCycleWindow(metaWindow))
                this._attachActor(actor, metaWindow);
            else if (metaWindow)
                this._watchWindow(metaWindow);
        }
    }

    disable() {
        if (this._origIsOverviewWindow) {
            Workspace.prototype._isOverviewWindow = this._origIsOverviewWindow;
            this._origIsOverviewWindow = null;
        }

        for (const [obj, id] of this._signals) {
            try {
                obj.disconnect(id);
            } catch {
                // Object already disposed
            }
        }
        this._signals = [];

        for (const [metaWindow, ids] of this._watchSignals.entries()) {
            for (const id of ids) {
                try {
                    metaWindow.disconnect(id);
                } catch {
                    // Window already unmanaged
                }
            }
        }
        this._watchSignals.clear();

        for (const [actor, entry] of this._trackedActors.entries()) {
            this._cleanupTrackedEntry(actor, entry, true);
        }
        this._trackedActors.clear();
    }

    _connect(obj, signalName, handler) {
        if (!obj)
            return;
        try {
            const id = obj.connect(signalName, handler);
            this._signals.push([obj, id]);
        } catch {
            // Ignore unsupported signal on a given GNOME Shell version
        }
    }

    _tryConnect(obj, signalName, handler, list) {
        if (!obj)
            return;
        try {
            const id = obj.connect(signalName, handler);
            list.push(id);
        } catch {
            // Ignore renamed/removed signals across GNOME 45-51
        }
    }

    _unwatchWindow(metaWindow) {
        const ids = this._watchSignals.get(metaWindow);
        if (!ids)
            return;
        for (const id of ids) {
            try {
                metaWindow.disconnect(id);
            } catch {
                // Ignore
            }
        }
        this._watchSignals.delete(metaWindow);
    }

    _watchWindow(metaWindow) {
        if (!metaWindow || this._watchSignals.has(metaWindow))
            return;
        if (isWallCycleWindow(metaWindow)) {
            const actor = metaWindow.get_compositor_private();
            if (actor)
                this._attachActor(actor, metaWindow);
            return;
        }

        const checkAndAttach = () => {
            if (!isWallCycleWindow(metaWindow))
                return;
            this._unwatchWindow(metaWindow);
            const actor = metaWindow.get_compositor_private();
            if (actor)
                this._attachActor(actor, metaWindow);
        };

        const ids = [];
        this._tryConnect(metaWindow, 'notify::wm-class', checkAndAttach, ids);
        this._tryConnect(metaWindow, 'notify::title', checkAndAttach, ids);
        this._tryConnect(metaWindow, 'unmanaged', () => this._unwatchWindow(metaWindow), ids);
        this._watchSignals.set(metaWindow, ids);
    }

    _cleanupTrackedEntry(actor, entry, restoreVisuals) {
        if (entry.idleId) {
            GLib.Source.remove(entry.idleId);
            entry.idleId = 0;
        }
        if (entry.settleTimerId) {
            GLib.Source.remove(entry.settleTimerId);
            entry.settleTimerId = 0;
        }
        for (const id of entry.winSignals) {
            try {
                entry.metaWindow.disconnect(id);
            } catch {
                // Window already unmanaged
            }
        }
        entry.winSignals = [];

        for (const id of entry.actorSignals) {
            try {
                if (!actor.is_destroyed?.())
                    actor.disconnect(id);
            } catch {
                // Actor already destroyed
            }
        }
        entry.actorSignals = [];

        if (restoreVisuals) {
            try {
                if (!actor.is_destroyed?.()) {
                    actor.set_translation(0, 0, 0);
                    actor.set_scale(1, 1);
                    actor.set_opacity(255);
                    actor.set_reactive(true);
                }
            } catch {
                // Ignore destroyed actor
            }
        }
    }

    _scheduleSync(actor) {
        const entry = this._trackedActors.get(actor);
        if (!entry || entry.idleId || actor.is_destroyed?.())
            return;

        entry.idleId = GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, () => {
            entry.idleId = 0;
            this._syncActor(actor, entry.metaWindow);
            return GLib.SOURCE_REMOVE;
        });
    }

    _syncActor(actor, metaWindow) {
        if (!actor || !metaWindow || actor.is_destroyed?.())
            return;
        if (Main.overview?.visible)
            return;

        const entry = this._trackedActors.get(actor);
        if (!entry || entry.inSync)
            return;
        entry.inSync = true;

        try {
            const winGroup = global.window_group;
            const bgGroup = Main.layoutManager?._backgroundGroup;

            // Keep MetaWindowActor inside its native global.window_group parent
            // (never reparent into MetaBackgroundGroup, which breaks Mutter 48-50
            // culling, damage tracking, and buffer-release scheduling). Placing it
            // directly above _backgroundGroup keeps it above GNOME's static wallpaper
            // and strictly below every normal window, Main.panel top bar, and dock.
            const parent = actor.get_parent();
            const alreadyAtBottom = bgGroup && parent === winGroup &&
                actor.get_previous_sibling?.() === bgGroup;

            try {
                if (!metaWindow.is_on_all_workspaces())
                    metaWindow.stick();
                if (metaWindow.minimized)
                    metaWindow.unminimize();
                if (metaWindow.fullscreen)
                    metaWindow.unmake_fullscreen();
                if (!alreadyAtBottom || global.display?.focus_window === metaWindow)
                    metaWindow.lower();
            } catch {
                // Ignore transient window state errors
            }

            if (winGroup && bgGroup && parent === winGroup &&
                bgGroup.get_parent?.() === winGroup && !alreadyAtBottom) {
                try {
                    winGroup.set_child_above_sibling(actor, bgGroup);
                } catch {
                    // Ignore
                }
            }

            actor.set_reactive(false);
            if (actor.opacity !== 255)
                actor.set_opacity(255);
            if (!actor.visible)
                actor.show();

            const monitors = Main.layoutManager?.monitors ?? [];
            let monIndex = -1;
            try {
                monIndex = metaWindow.get_monitor?.() ?? -1;
            } catch {
                monIndex = -1;
            }
            const mon = (monIndex >= 0 && monitors[monIndex])
                ? monitors[monIndex]
                : Main.layoutManager?.primaryMonitor;
            if (!mon)
                return;

            // Visually pin the actor to the full monitor bounds so Mutter's
            // workarea strut offset never leaves gaps behind the top bar or dock.
            const ax = Number.isFinite(actor.x) ? actor.x : 0;
            const ay = Number.isFinite(actor.y) ? actor.y : 0;
            actor.set_pivot_point(0, 0);
            actor.set_translation(mon.x - ax, mon.y - ay, 0);

            const aw = actor.width;
            const ah = actor.height;
            if (aw > 0 && ah > 0 && (Math.abs(aw - mon.width) > 2 || Math.abs(ah - mon.height) > 2)) {
                actor.set_scale(mon.width / aw, mon.height / ah);
            } else {
                actor.set_scale(1, 1);
            }
        } finally {
            entry.inSync = false;
        }
    }

    _attachActor(actor, metaWindow) {
        if (!actor || !metaWindow || actor.is_destroyed?.())
            return;

        if (this._trackedActors.has(actor)) {
            this._scheduleSync(actor);
            return;
        }

        const entry = {
            metaWindow,
            actorSignals: [],
            winSignals: [],
            idleId: 0,
            settleTimerId: 0,
            inSync: false,
        };
        this._trackedActors.set(actor, entry);

        // Always defer sync to GLib.idle_add so we never mutate Clutter state
        // or animations synchronously inside Mutter layout/animation C callbacks.
        const schedule = () => this._scheduleSync(actor);

        this._tryConnect(actor, 'notify::x', schedule, entry.actorSignals);
        this._tryConnect(actor, 'notify::y', schedule, entry.actorSignals);
        this._tryConnect(actor, 'notify::width', schedule, entry.actorSignals);
        this._tryConnect(actor, 'notify::height', schedule, entry.actorSignals);
        this._tryConnect(actor, 'notify::visible', () => {
            if (!entry.inSync && !actor.visible && !Main.overview?.visible)
                this._scheduleSync(actor);
        }, entry.actorSignals);
        this._tryConnect(actor, 'notify::opacity', () => {
            if (!entry.inSync && actor.opacity < 255)
                this._scheduleSync(actor);
        }, entry.actorSignals);
        this._tryConnect(actor, 'destroy', () => {
            const tracked = this._trackedActors.get(actor);
            if (tracked) {
                this._trackedActors.delete(actor);
                this._cleanupTrackedEntry(actor, tracked, false);
            }
        }, entry.actorSignals);

        this._tryConnect(metaWindow, 'notify::fullscreen', schedule, entry.winSignals);
        this._tryConnect(metaWindow, 'notify::minimized', schedule, entry.winSignals);
        this._tryConnect(metaWindow, 'position-changed', schedule, entry.winSignals);
        this._tryConnect(metaWindow, 'size-changed', schedule, entry.winSignals);

        this._scheduleSync(actor);

        // One final alignment pass after GNOME's 250ms map animation finishes.
        entry.settleTimerId = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 350, () => {
            entry.settleTimerId = 0;
            this._scheduleSync(actor);
            return GLib.SOURCE_REMOVE;
        });
    }
}
