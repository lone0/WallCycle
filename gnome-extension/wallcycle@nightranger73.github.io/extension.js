import GLib from 'gi://GLib';
import Meta from 'gi://Meta';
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

        this._connect(Main.layoutManager, 'monitors-changed', () => {
            for (const [actor, entry] of this._trackedActors.entries())
                this._syncActor(actor, entry.metaWindow);
        });

        const bgGroup = Main.layoutManager?._backgroundGroup;
        if (bgGroup) {
            this._connect(bgGroup, 'child-added', (_container, child) => {
                if (this._trackedActors.has(child))
                    return;
                for (const [actor, entry] of this._trackedActors.entries())
                    this._syncActor(actor, entry.metaWindow);
            });
        }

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

    _cleanupTrackedEntry(actor, entry, restoreParent) {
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

        if (restoreParent) {
            try {
                if (!actor.is_destroyed?.()) {
                    actor.set_translation(0, 0, 0);
                    actor.set_scale(1, 1);
                    actor.set_opacity(255);
                    const parent = actor.get_parent();
                    if (parent === Main.layoutManager?._backgroundGroup && global.window_group) {
                        parent.remove_child(actor);
                        global.window_group.add_child(actor);
                    }
                    actor.set_reactive(true);
                }
            } catch {
                // Ignore destroyed actor
            }
        }
    }

    _unmaximizeWindow(metaWindow) {
        try {
            const isMaximized = typeof metaWindow.is_maximized === 'function'
                ? metaWindow.is_maximized()
                : (metaWindow.get_maximized?.() ?? 0) !== 0;
            if (!isMaximized)
                return;
            if (Meta.MaximizeFlags?.BOTH !== undefined)
                metaWindow.unmaximize(Meta.MaximizeFlags.BOTH);
            else
                metaWindow.unmaximize();
        } catch {
            try {
                metaWindow.unmaximize();
            } catch {
                // Ignore across GNOME Shell versions
            }
        }
    }

    _syncActor(actor, metaWindow) {
        if (!actor || !metaWindow || actor.is_destroyed?.())
            return;

        const entry = this._trackedActors.get(actor);
        if (entry?.inSync)
            return;
        if (entry)
            entry.inSync = true;

        try {
            // Cancel any GNOME Shell _mapWindow fade/scale ease BEFORE reparenting;
            // reparenting mid-ease aborts Clutter transitions while opacity is still 0.
            try {
                actor.remove_all_transitions?.();
            } catch {
                // Ignore
            }

            const bgGroup = Main.layoutManager?._backgroundGroup;
            const parent = actor.get_parent();
            if (bgGroup && parent && parent !== bgGroup) {
                parent.remove_child(actor);
                bgGroup.add_child(actor);
            }
            // Keep our live wallpaper above GNOME's static MetaBackgroundActor inside
            // _backgroundGroup (the entire group remains strictly below all windows,
            // Main.panel top bar, and docks).
            if (bgGroup && actor.get_parent() === bgGroup) {
                try {
                    bgGroup.set_child_above_sibling(actor, null);
                } catch {
                    // Ignore
                }
            }

            actor.set_reactive(false);
            actor.set_opacity(255);
            actor.show();

            try {
                if (!metaWindow.is_on_all_workspaces())
                    metaWindow.stick();
                // Keep the wallpaper strictly out of fullscreen so GNOME Shell never
                // hides Main.panel (top bar) or docks via get_monitor_in_fullscreen().
                if (metaWindow.fullscreen)
                    metaWindow.unmake_fullscreen();
                this._unmaximizeWindow(metaWindow);
                metaWindow.lower();
            } catch {
                // Ignore transient window state errors
            }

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

            // Visually pin the actor to the full monitor bounds inside _backgroundGroup
            // so Mutter's non-fullscreen workarea strut offset never leaves gaps under
            // the top bar or dock.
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
            if (entry)
                entry.inSync = false;
        }
    }

    _attachActor(actor, metaWindow) {
        if (!actor || !metaWindow || actor.is_destroyed?.())
            return;

        if (this._trackedActors.has(actor)) {
            this._syncActor(actor, metaWindow);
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

        const sync = () => this._syncActor(actor, metaWindow);

        this._tryConnect(actor, 'notify::x', sync, entry.actorSignals);
        this._tryConnect(actor, 'notify::y', sync, entry.actorSignals);
        this._tryConnect(actor, 'notify::width', sync, entry.actorSignals);
        this._tryConnect(actor, 'notify::height', sync, entry.actorSignals);
        this._tryConnect(actor, 'notify::opacity', () => {
            if (!entry.inSync && actor.opacity < 255)
                this._syncActor(actor, metaWindow);
        }, entry.actorSignals);
        this._tryConnect(actor, 'destroy', () => {
            const tracked = this._trackedActors.get(actor);
            if (tracked) {
                this._trackedActors.delete(actor);
                this._cleanupTrackedEntry(actor, tracked, false);
            }
        }, entry.actorSignals);

        this._tryConnect(metaWindow, 'notify::fullscreen', sync, entry.winSignals);
        this._tryConnect(metaWindow, 'position-changed', sync, entry.winSignals);
        this._tryConnect(metaWindow, 'size-changed', sync, entry.winSignals);

        this._syncActor(actor, metaWindow);

        // Re-align once after GNOME Shell completes its initial map/constraint pass,
        // and once more after GNOME's 250ms map-window animation window settles.
        entry.idleId = GLib.idle_add(GLib.PRIORITY_DEFAULT_IDLE, () => {
            entry.idleId = 0;
            this._syncActor(actor, metaWindow);
            return GLib.SOURCE_REMOVE;
        });

        entry.settleTimerId = GLib.timeout_add(GLib.PRIORITY_DEFAULT, 320, () => {
            entry.settleTimerId = 0;
            this._syncActor(actor, metaWindow);
            return GLib.SOURCE_REMOVE;
        });
    }
}
