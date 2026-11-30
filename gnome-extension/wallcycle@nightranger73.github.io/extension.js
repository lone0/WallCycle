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
        this._trackedActors = new Set();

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

        for (const actor of global.get_window_actors()) {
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

        for (const actor of this._trackedActors) {
            try {
                if (actor.is_destroyed?.())
                    continue;
                const parent = actor.get_parent();
                if (parent === Main.layoutManager._backgroundGroup && global.window_group) {
                    parent.remove_child(actor);
                    global.window_group.add_child(actor);
                }
                actor.set_reactive(true);
            } catch {
                // Ignore destroyed actor
            }
        }
        this._trackedActors.clear();
    }

    _connect(obj, signalName, handler) {
        if (!obj)
            return;
        const id = obj.connect(signalName, handler);
        this._signals.push([obj, id]);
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

        const ids = [
            metaWindow.connect('notify::wm-class', checkAndAttach),
            metaWindow.connect('notify::title', checkAndAttach),
            metaWindow.connect('unmanaged', () => this._unwatchWindow(metaWindow)),
        ];
        this._watchSignals.set(metaWindow, ids);
    }

    _attachActor(actor, metaWindow) {
        if (!actor || !metaWindow || actor.is_destroyed?.())
            return;

        this._trackedActors.add(actor);

        const bgGroup = Main.layoutManager?._backgroundGroup;
        const parent = actor.get_parent();
        if (bgGroup && parent && parent !== bgGroup) {
            parent.remove_child(actor);
            bgGroup.add_child(actor);
        }

        actor.set_reactive(false);
        try {
            if (!metaWindow.is_on_all_workspaces())
                metaWindow.stick();
            if (!metaWindow.fullscreen)
                metaWindow.make_fullscreen();
            metaWindow.lower();
        } catch {
            // Ignore transient window state errors
        }

        const destroyId = actor.connect('destroy', () => {
            this._trackedActors.delete(actor);
        });
        this._signals.push([actor, destroyId]);
    }
}
