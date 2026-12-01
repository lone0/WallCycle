unit uWaylandLayer;

{$mode objfpc}{$H+}
{$packrecords c}

interface

{$IFDEF LINUX}
uses
  BaseUnix, SysUtils, Classes, Process, FileUtil, ctypes, dynlibs, GL, GLExt;

type
  TGnomeExtState = (
    gesNone,
    gesWallCycleEnabled,
    gesWallCycleDisabled,
    gesHanabiEnabled,
    gesHidamariEnabled
  );

{ Detects installed/enabled GNOME Shell background helper extensions
  (wallcycle@nightranger73.github.io, hanabi-extension@jeffshee.github.io,
  hidamari@jeffshee.github.io) with bounded timeouts. }
function DetectGnomeBackgroundExtension(out DetailMsg: string): TGnomeExtState;
function GetWaylandLayerModeName: string;

{ Initializes a native Wayland EGL surface via zwlr_layer_shell_v1 on the
  BACKGROUND layer (-1 exclusive zone), or on GNOME Mutter via xdg_toplevel when
  wallcycle@nightranger73.github.io is enabled, isolated on its own wl_display
  socket so it stays 100% compatible with GTK2 / Qt5 / Qt6 main-thread LCL UI.
  Returns False cleanly on X11 or unsupported compositors. }
function InitWaylandBackgroundSurface(out AWidth, AHeight: Integer): Boolean;
function GetWaylandSurfaceSize(out AWidth, AHeight: Integer): Boolean;
function GetWaylandLastError: string;
function SwapWaylandEGLBuffers: Boolean;
function PlatformPollEvents: Boolean;
procedure ShutdownWaylandLayer;
{$ENDIF}

implementation

{$IFDEF LINUX}
const
  WALLCYCLE_GNOME_EXT_UUID = 'wallcycle@nightranger73.github.io';
  HANABI_GNOME_EXT_UUID    = 'hanabi-extension@jeffshee.github.io';
  HIDAMARI_GNOME_EXT_UUID  = 'hidamari@jeffshee.github.io';

type
  Pwl_interface = ^Twl_interface;
  PPwl_interface = ^Pwl_interface;
  Pwl_message = ^Twl_message;

  Twl_message = record
    name: PChar;
    signature: PChar;
    types: PPwl_interface;
  end;

  Twl_interface = record
    name: PChar;
    version: cint;
    method_count: cint;
    methods: Pwl_message;
    event_count: cint;
    events: Pwl_message;
  end;

  Pwl_argument = ^Twl_argument;
  Twl_argument = record
    case Integer of
      0: (i: cint32);
      1: (u: cuint32);
      2: (f: cint32);
      3: (s: PChar);
      4: (o: Pointer);
      5: (n: cuint32);
      6: (a: Pointer);
      7: (h: cint32);
  end;

  Pwl_display = Pointer;
  Pwl_proxy = Pointer;
  Pwl_egl_window = Pointer;
  TEGLDisplay = Pointer;
  TEGLSurface = Pointer;
  TEGLContext = Pointer;
  TEGLConfig = Pointer;

  Twl_registry_listener = record
    global: procedure(data: Pointer; registry: Pwl_proxy; name: cuint32;
      iface: PChar; version: cuint32); cdecl;
    global_remove: procedure(data: Pointer; registry: Pwl_proxy; name: cuint32); cdecl;
  end;

  Tzwlr_layer_surface_listener = record
    configure: procedure(data: Pointer; layer_surface: Pwl_proxy;
      serial, width, height: cuint32); cdecl;
    closed: procedure(data: Pointer; layer_surface: Pwl_proxy); cdecl;
  end;

  Txdg_wm_base_listener = record
    ping: procedure(data: Pointer; wm_base: Pwl_proxy; serial: cuint32); cdecl;
  end;

  Txdg_surface_listener = record
    configure: procedure(data: Pointer; xdg_surface: Pwl_proxy; serial: cuint32); cdecl;
  end;

  Twl_output_listener = record
    geometry: procedure(data: Pointer; output: Pwl_proxy;
      x, y, physical_width, physical_height, subpixel: cint32;
      make, model: PChar; transform: cint32); cdecl;
    mode: procedure(data: Pointer; output: Pwl_proxy;
      flags: cuint32; width, height, refresh: cint32); cdecl;
    done: procedure(data: Pointer; output: Pwl_proxy); cdecl;
    scale: procedure(data: Pointer; output: Pwl_proxy; factor: cint32); cdecl;
  end;

  Txdg_toplevel_listener = record
    configure: procedure(data: Pointer; toplevel: Pwl_proxy;
      width, height: cint32; states: Pointer); cdecl;
    close: procedure(data: Pointer; toplevel: Pwl_proxy); cdecl;
  end;

const
  WL_DISPLAY_GET_REGISTRY = 1;
  WL_REGISTRY_BIND = 0;
  WL_COMPOSITOR_CREATE_SURFACE = 0;
  WL_COMPOSITOR_CREATE_REGION = 1;
  WL_REGION_DESTROY = 0;
  WL_SURFACE_DESTROY = 0;
  WL_SURFACE_SET_INPUT_REGION = 5;
  WL_SURFACE_COMMIT = 6;
  WL_SURFACE_SET_BUFFER_SCALE = 8;

  ZWLR_LAYER_SHELL_GET_LAYER_SURFACE = 0;
  ZWLR_LAYER_SURFACE_SET_SIZE = 0;
  ZWLR_LAYER_SURFACE_SET_ANCHOR = 1;
  ZWLR_LAYER_SURFACE_SET_EXCLUSIVE_ZONE = 2;
  ZWLR_LAYER_SURFACE_SET_KEYBOARD_INTERACTIVITY = 4;
  ZWLR_LAYER_SURFACE_ACK_CONFIGURE = 6;
  ZWLR_LAYER_SURFACE_DESTROY = 7;

  ZWLR_LAYER_SHELL_V1_LAYER_BACKGROUND = 0;
  ZWLR_LAYER_SURFACE_V1_ANCHOR_ALL = $0F;

  XDG_WM_BASE_DESTROY = 0;
  XDG_WM_BASE_GET_XDG_SURFACE = 2;
  XDG_WM_BASE_PONG = 3;

  XDG_SURFACE_DESTROY = 0;
  XDG_SURFACE_GET_TOPLEVEL = 1;
  XDG_SURFACE_ACK_CONFIGURE = 4;

  XDG_TOPLEVEL_DESTROY = 0;
  XDG_TOPLEVEL_SET_TITLE = 2;
  XDG_TOPLEVEL_SET_APP_ID = 3;
  XDG_TOPLEVEL_SET_FULLSCREEN = 11;

var
  LibWL: TLibHandle = NilHandle;
  LibWLEGL: TLibHandle = NilHandle;
  LibEGL: TLibHandle = NilHandle;
  GWLDisplay: Pwl_display = nil;
  GWLRegistry: Pwl_proxy = nil;
  GWLCompositor: Pwl_proxy = nil;
  GWLCompositorVer: cuint32 = 1;
  GWLOutput: Pwl_proxy = nil;
  GWLSurface: Pwl_proxy = nil;
  GWLLayerShell: Pwl_proxy = nil;
  GWLLayerSurface: Pwl_proxy = nil;
  GWLXdgWmBase: Pwl_proxy = nil;
  GWLXdgSurface: Pwl_proxy = nil;
  GWLXdgToplevel: Pwl_proxy = nil;
  GWLEglWin: Pwl_egl_window = nil;
  GEGLDisplay: TEGLDisplay = nil;
  GEGLSurface: TEGLSurface = nil;
  GEGLContext: TEGLContext = nil;

  GConfigured: Boolean = False;
  GClosedRequested: Boolean = False;
  GConfiguredWidth: Integer = 1920;
  GConfiguredHeight: Integer = 1080;
  GOutputWidth: Integer = 0;
  GOutputHeight: Integer = 0;
  GOutputScale: Integer = 1;
  GBufferScale: Integer = 1;
  GPendingXdgW: Integer = 0;
  GPendingXdgH: Integer = 0;
  GLastError: string = '';
  GWLActiveMode: string = '';

  wl_registry_interface: Pwl_interface = nil;
  wl_compositor_interface: Pwl_interface = nil;
  wl_surface_interface: Pwl_interface = nil;
  wl_region_interface: Pwl_interface = nil;
  wl_output_interface: Pwl_interface = nil;

  zwlr_layer_shell_v1_interface: Twl_interface;
  zwlr_layer_surface_v1_interface: Twl_interface;
  LayerShellMethods: array[0..1] of Twl_message;
  LayerSurfaceMethods: array[0..8] of Twl_message;
  LayerSurfaceEvents: array[0..1] of Twl_message;
  GetLayerSurfaceTypes: array[0..4] of Pwl_interface;

  xdg_wm_base_interface: Twl_interface;
  xdg_surface_interface: Twl_interface;
  xdg_toplevel_interface: Twl_interface;
  XdgWmBaseMethods: array[0..3] of Twl_message;
  XdgWmBaseEvents: array[0..0] of Twl_message;
  GetXdgSurfaceTypes: array[0..1] of Pwl_interface;
  XdgSurfaceMethods: array[0..4] of Twl_message;
  XdgSurfaceEvents: array[0..0] of Twl_message;
  GetXdgToplevelTypes: array[0..0] of Pwl_interface;
  XdgToplevelMethods: array[0..13] of Twl_message;
  XdgToplevelEvents: array[0..1] of Twl_message;
  XdgFullscreenTypes: array[0..0] of Pwl_interface;

  GRegistryListener: Twl_registry_listener;
  GOutputListener: Twl_output_listener;
  GLayerSurfaceListener: Tzwlr_layer_surface_listener;
  GXdgWmBaseListener: Txdg_wm_base_listener;
  GXdgSurfaceListener: Txdg_surface_listener;
  GXdgToplevelListener: Txdg_toplevel_listener;

  wl_display_connect: function(name: PChar): Pwl_display; cdecl;
  wl_display_disconnect: procedure(dpy: Pwl_display); cdecl;
  wl_display_dispatch_pending: function(dpy: Pwl_display): cint; cdecl;
  wl_display_flush: function(dpy: Pwl_display): cint; cdecl;
  wl_display_roundtrip: function(dpy: Pwl_display): cint; cdecl;
  wl_display_get_error: function(dpy: Pwl_display): cint; cdecl;
  wl_display_get_fd: function(dpy: Pwl_display): cint; cdecl;
  wl_display_prepare_read: function(dpy: Pwl_display): cint; cdecl;
  wl_display_read_events: function(dpy: Pwl_display): cint; cdecl;
  wl_display_cancel_read: procedure(dpy: Pwl_display); cdecl;
  wl_proxy_add_listener: function(proxy: Pwl_proxy; impl: Pointer; data: Pointer): cint; cdecl;
  wl_proxy_destroy: procedure(proxy: Pwl_proxy); cdecl;

  // Non-variadic libwayland-client marshaling (ABI safe on x86_64/aarch64)
  wl_proxy_marshal_array: procedure(proxy: Pwl_proxy; opcode: cuint32;
    args: Pwl_argument); cdecl;
  wl_proxy_marshal_array_constructor: function(proxy: Pwl_proxy; opcode: cuint32;
    args: Pwl_argument; iface: Pwl_interface): Pwl_proxy; cdecl;
  wl_proxy_marshal_array_constructor_versioned: function(proxy: Pwl_proxy;
    opcode: cuint32; args: Pwl_argument; iface: Pwl_interface;
    version: cuint32): Pwl_proxy; cdecl;

  wl_egl_window_create: function(surface: Pwl_proxy; w, h: cint): Pwl_egl_window; cdecl;
  wl_egl_window_destroy: procedure(win: Pwl_egl_window); cdecl;
  wl_egl_window_resize: procedure(win: Pwl_egl_window; w, h, dx, dy: cint); cdecl;

  eglGetDisplay: function(native_dpy: Pointer): TEGLDisplay; cdecl;
  eglInitialize: function(dpy: TEGLDisplay; major, minor: PInteger): cint; cdecl;
  eglBindAPI: function(api: LongWord): cint; cdecl;
  eglChooseConfig: function(dpy: TEGLDisplay; attrib: PInteger; cfg: PPointer;
    sz: cint; num: PInteger): cint; cdecl;
  eglCreateContext: function(dpy: TEGLDisplay; cfg: TEGLConfig; share: TEGLContext;
    attrib: PInteger): TEGLContext; cdecl;
  eglCreateWindowSurface: function(dpy: TEGLDisplay; cfg: TEGLConfig; win: Pointer;
    attrib: PInteger): TEGLSurface; cdecl;
  eglMakeCurrent: function(dpy: TEGLDisplay; draw, read: TEGLSurface;
    ctx: TEGLContext): cint; cdecl;
  eglDestroySurface: function(dpy: TEGLDisplay; surf: TEGLSurface): cint; cdecl;
  eglDestroyContext: function(dpy: TEGLDisplay; ctx: TEGLContext): cint; cdecl;
  eglTerminate: function(dpy: TEGLDisplay): cint; cdecl;
  eglSwapInterval: function(dpy: TEGLDisplay; interval: cint): cint; cdecl;
  eglSwapBuffers: function(dpy: TEGLDisplay; surf: TEGLSurface): cint; cdecl;
  eglGetProcAddress: function(procname: PChar): Pointer; cdecl;

function GetWaylandLastError: string;
begin
  Result := GLastError;
end;

function GetWaylandLayerModeName: string;
begin
  if GWLActiveMode <> '' then
    Result := GWLActiveMode
  else
    Result := 'Wayland zwlr_layer_shell_v1';
end;

function RunGnomeExtCmd(const Exe: string; const Params: array of string;
  out OutputStr: string; TimeoutMs: Integer = 1500): Boolean;
var
  P: TProcess;
  I, BytesRead: Integer;
  MS: TMemoryStream;
  Buf: array[0..2047] of Byte;
  StartTick: QWord;
begin
  Result := False;
  OutputStr := '';
  if Exe = '' then Exit;
  P := TProcess.Create(nil);
  MS := TMemoryStream.Create;
  try
    P.Executable := Exe;
    for I := Low(Params) to High(Params) do
      P.Parameters.Add(Params[I]);
    P.Options := [poUsePipes, poStderrToOutPut, poNoConsole];
    try
      P.Execute;
      StartTick := GetTickCount64;
      while P.Running or (P.Output.NumBytesAvailable > 0) do
      begin
        if P.Output.NumBytesAvailable > 0 then
        begin
          BytesRead := P.Output.Read(Buf, SizeOf(Buf));
          if BytesRead > 0 then
            MS.WriteBuffer(Buf, BytesRead);
        end
        else
        begin
          if (TimeoutMs > 0) and ((GetTickCount64 - StartTick) >= QWord(TimeoutMs)) then
          begin
            if P.Running then P.Terminate(1);
            Exit(False);
          end;
          Sleep(10);
        end;
      end;
      if MS.Size > 0 then
      begin
        SetLength(OutputStr, MS.Size);
        MS.Position := 0;
        MS.ReadBuffer(OutputStr[1], MS.Size);
        OutputStr := Trim(OutputStr);
      end;
      Result := (P.ExitStatus = 0);
    except
      Result := False;
    end;
  finally
    MS.Free;
    P.Free;
  end;
end;

function GnomeExtDirExists(const UUID: string): Boolean;
var
  HomeDir: string;
begin
  HomeDir := IncludeTrailingPathDelimiter(GetEnvironmentVariable('HOME'));
  Result := DirectoryExists(HomeDir + '.local/share/gnome-shell/extensions/' + UUID) or
            DirectoryExists('/usr/share/gnome-shell/extensions/' + UUID) or
            DirectoryExists('/usr/local/share/gnome-shell/extensions/' + UUID);
end;

function ListContainsExt(const ListText, UUID: string): Boolean;
var
  SL: TStringList;
  I: Integer;
begin
  Result := False;
  if Trim(ListText) = '' then Exit;
  SL := TStringList.Create;
  try
    SL.Text := ListText;
    for I := 0 to SL.Count - 1 do
      if SameText(Trim(SL[I]), UUID) then
        Exit(True);
  finally
    SL.Free;
  end;
end;

function DetectGnomeBackgroundExtension(out DetailMsg: string): TGnomeExtState;
var
  CliPath, EnabledOut, AllOut: string;
begin
  Result := gesNone;
  DetailMsg := '';
  CliPath := FindDefaultExecutablePath('gnome-extensions');
  if CliPath <> '' then
  begin
    if RunGnomeExtCmd(CliPath, ['list', '--enabled'], EnabledOut, 1500) then
    begin
      if ListContainsExt(EnabledOut, WALLCYCLE_GNOME_EXT_UUID) then
      begin
        DetailMsg := 'wallcycle@nightranger73.github.io enabled';
        Exit(gesWallCycleEnabled);
      end;
      if ListContainsExt(EnabledOut, HANABI_GNOME_EXT_UUID) then
      begin
        DetailMsg := 'hanabi-extension@jeffshee.github.io enabled (no external GL host; install WallCycle GNOME extension for shaders)';
        Exit(gesHanabiEnabled);
      end;
      if ListContainsExt(EnabledOut, HIDAMARI_GNOME_EXT_UUID) then
      begin
        DetailMsg := 'hidamari@jeffshee.github.io enabled (no external GL host; install WallCycle GNOME extension for shaders)';
        Exit(gesHidamariEnabled);
      end;
    end;

    if RunGnomeExtCmd(CliPath, ['list'], AllOut, 1500) then
    begin
      if ListContainsExt(AllOut, WALLCYCLE_GNOME_EXT_UUID) then
      begin
        DetailMsg := 'wallcycle@nightranger73.github.io installed but disabled (run: gnome-extensions enable wallcycle@nightranger73.github.io)';
        Exit(gesWallCycleDisabled);
      end;
    end;
  end;

  if GnomeExtDirExists(WALLCYCLE_GNOME_EXT_UUID) then
  begin
    DetailMsg := 'wallcycle@nightranger73.github.io found on disk (enable via: gnome-extensions enable wallcycle@nightranger73.github.io)';
    Exit(gesWallCycleDisabled);
  end;
  if GnomeExtDirExists(HANABI_GNOME_EXT_UUID) then
  begin
    DetailMsg := 'Hanabi folder found (video-only extension)';
    Exit(gesHanabiEnabled);
  end;
  if GnomeExtDirExists(HIDAMARI_GNOME_EXT_UUID) then
  begin
    DetailMsg := 'Hidamari folder found (video-only extension)';
    Exit(gesHidamariEnabled);
  end;
end;

procedure InitLayerShellInterfaces;
begin
  GetLayerSurfaceTypes[0] := @zwlr_layer_surface_v1_interface;
  GetLayerSurfaceTypes[1] := wl_surface_interface;
  GetLayerSurfaceTypes[2] := wl_output_interface;
  GetLayerSurfaceTypes[3] := nil;
  GetLayerSurfaceTypes[4] := nil;

  LayerShellMethods[0].name := 'get_layer_surface';
  LayerShellMethods[0].signature := 'no?ous';
  LayerShellMethods[0].types := @GetLayerSurfaceTypes[0];
  LayerShellMethods[1].name := 'destroy';
  LayerShellMethods[1].signature := '';
  LayerShellMethods[1].types := nil;

  zwlr_layer_shell_v1_interface.name := 'zwlr_layer_shell_v1';
  zwlr_layer_shell_v1_interface.version := 4;
  zwlr_layer_shell_v1_interface.method_count := 2;
  zwlr_layer_shell_v1_interface.methods := @LayerShellMethods[0];
  zwlr_layer_shell_v1_interface.event_count := 0;
  zwlr_layer_shell_v1_interface.events := nil;

  LayerSurfaceMethods[0].name := 'set_size';
  LayerSurfaceMethods[0].signature := 'uu';
  LayerSurfaceMethods[0].types := nil;
  LayerSurfaceMethods[1].name := 'set_anchor';
  LayerSurfaceMethods[1].signature := 'u';
  LayerSurfaceMethods[1].types := nil;
  LayerSurfaceMethods[2].name := 'set_exclusive_zone';
  LayerSurfaceMethods[2].signature := 'i';
  LayerSurfaceMethods[2].types := nil;
  LayerSurfaceMethods[3].name := 'set_margin';
  LayerSurfaceMethods[3].signature := 'iiii';
  LayerSurfaceMethods[3].types := nil;
  LayerSurfaceMethods[4].name := 'set_keyboard_interactivity';
  LayerSurfaceMethods[4].signature := 'u';
  LayerSurfaceMethods[4].types := nil;
  LayerSurfaceMethods[5].name := 'get_popup';
  LayerSurfaceMethods[5].signature := 'o';
  LayerSurfaceMethods[5].types := nil;
  LayerSurfaceMethods[6].name := 'ack_configure';
  LayerSurfaceMethods[6].signature := 'u';
  LayerSurfaceMethods[6].types := nil;
  LayerSurfaceMethods[7].name := 'destroy';
  LayerSurfaceMethods[7].signature := '';
  LayerSurfaceMethods[7].types := nil;
  LayerSurfaceMethods[8].name := 'set_layer';
  LayerSurfaceMethods[8].signature := '2u';
  LayerSurfaceMethods[8].types := nil;

  LayerSurfaceEvents[0].name := 'configure';
  LayerSurfaceEvents[0].signature := 'uuu';
  LayerSurfaceEvents[0].types := nil;
  LayerSurfaceEvents[1].name := 'closed';
  LayerSurfaceEvents[1].signature := '';
  LayerSurfaceEvents[1].types := nil;

  zwlr_layer_surface_v1_interface.name := 'zwlr_layer_surface_v1';
  zwlr_layer_surface_v1_interface.version := 4;
  zwlr_layer_surface_v1_interface.method_count := 9;
  zwlr_layer_surface_v1_interface.methods := @LayerSurfaceMethods[0];
  zwlr_layer_surface_v1_interface.event_count := 2;
  zwlr_layer_surface_v1_interface.events := @LayerSurfaceEvents[0];
end;

procedure InitXdgShellInterfaces;
begin
  GetXdgSurfaceTypes[0] := @xdg_surface_interface;
  GetXdgSurfaceTypes[1] := wl_surface_interface;

  XdgWmBaseMethods[0].name := 'destroy';
  XdgWmBaseMethods[0].signature := '';
  XdgWmBaseMethods[0].types := nil;
  XdgWmBaseMethods[1].name := 'create_positioner';
  XdgWmBaseMethods[1].signature := 'n';
  XdgWmBaseMethods[1].types := nil;
  XdgWmBaseMethods[2].name := 'get_xdg_surface';
  XdgWmBaseMethods[2].signature := 'no';
  XdgWmBaseMethods[2].types := @GetXdgSurfaceTypes[0];
  XdgWmBaseMethods[3].name := 'pong';
  XdgWmBaseMethods[3].signature := 'u';
  XdgWmBaseMethods[3].types := nil;

  XdgWmBaseEvents[0].name := 'ping';
  XdgWmBaseEvents[0].signature := 'u';
  XdgWmBaseEvents[0].types := nil;

  xdg_wm_base_interface.name := 'xdg_wm_base';
  xdg_wm_base_interface.version := 1;
  xdg_wm_base_interface.method_count := 4;
  xdg_wm_base_interface.methods := @XdgWmBaseMethods[0];
  xdg_wm_base_interface.event_count := 1;
  xdg_wm_base_interface.events := @XdgWmBaseEvents[0];

  GetXdgToplevelTypes[0] := @xdg_toplevel_interface;

  XdgSurfaceMethods[0].name := 'destroy';
  XdgSurfaceMethods[0].signature := '';
  XdgSurfaceMethods[0].types := nil;
  XdgSurfaceMethods[1].name := 'get_toplevel';
  XdgSurfaceMethods[1].signature := 'n';
  XdgSurfaceMethods[1].types := @GetXdgToplevelTypes[0];
  XdgSurfaceMethods[2].name := 'get_popup';
  XdgSurfaceMethods[2].signature := 'n?oo';
  XdgSurfaceMethods[2].types := nil;
  XdgSurfaceMethods[3].name := 'set_window_geometry';
  XdgSurfaceMethods[3].signature := 'iiii';
  XdgSurfaceMethods[3].types := nil;
  XdgSurfaceMethods[4].name := 'ack_configure';
  XdgSurfaceMethods[4].signature := 'u';
  XdgSurfaceMethods[4].types := nil;

  XdgSurfaceEvents[0].name := 'configure';
  XdgSurfaceEvents[0].signature := 'u';
  XdgSurfaceEvents[0].types := nil;

  xdg_surface_interface.name := 'xdg_surface';
  xdg_surface_interface.version := 1;
  xdg_surface_interface.method_count := 5;
  xdg_surface_interface.methods := @XdgSurfaceMethods[0];
  xdg_surface_interface.event_count := 1;
  xdg_surface_interface.events := @XdgSurfaceEvents[0];

  XdgFullscreenTypes[0] := wl_output_interface;

  XdgToplevelMethods[0].name := 'destroy';
  XdgToplevelMethods[0].signature := '';
  XdgToplevelMethods[0].types := nil;
  XdgToplevelMethods[1].name := 'set_parent';
  XdgToplevelMethods[1].signature := '?o';
  XdgToplevelMethods[1].types := nil;
  XdgToplevelMethods[2].name := 'set_title';
  XdgToplevelMethods[2].signature := 's';
  XdgToplevelMethods[2].types := nil;
  XdgToplevelMethods[3].name := 'set_app_id';
  XdgToplevelMethods[3].signature := 's';
  XdgToplevelMethods[3].types := nil;
  XdgToplevelMethods[4].name := 'show_window_menu';
  XdgToplevelMethods[4].signature := 'ouii';
  XdgToplevelMethods[4].types := nil;
  XdgToplevelMethods[5].name := 'move';
  XdgToplevelMethods[5].signature := 'ou';
  XdgToplevelMethods[5].types := nil;
  XdgToplevelMethods[6].name := 'resize';
  XdgToplevelMethods[6].signature := 'ouu';
  XdgToplevelMethods[6].types := nil;
  XdgToplevelMethods[7].name := 'set_max_size';
  XdgToplevelMethods[7].signature := 'ii';
  XdgToplevelMethods[7].types := nil;
  XdgToplevelMethods[8].name := 'set_min_size';
  XdgToplevelMethods[8].signature := 'ii';
  XdgToplevelMethods[8].types := nil;
  XdgToplevelMethods[9].name := 'set_maximized';
  XdgToplevelMethods[9].signature := '';
  XdgToplevelMethods[9].types := nil;
  XdgToplevelMethods[10].name := 'unset_maximized';
  XdgToplevelMethods[10].signature := '';
  XdgToplevelMethods[10].types := nil;
  XdgToplevelMethods[11].name := 'set_fullscreen';
  XdgToplevelMethods[11].signature := '?o';
  XdgToplevelMethods[11].types := @XdgFullscreenTypes[0];
  XdgToplevelMethods[12].name := 'unset_fullscreen';
  XdgToplevelMethods[12].signature := '';
  XdgToplevelMethods[12].types := nil;
  XdgToplevelMethods[13].name := 'set_minimized';
  XdgToplevelMethods[13].signature := '';
  XdgToplevelMethods[13].types := nil;

  XdgToplevelEvents[0].name := 'configure';
  XdgToplevelEvents[0].signature := 'iia';
  XdgToplevelEvents[0].types := nil;
  XdgToplevelEvents[1].name := 'close';
  XdgToplevelEvents[1].signature := '';
  XdgToplevelEvents[1].types := nil;

  xdg_toplevel_interface.name := 'xdg_toplevel';
  xdg_toplevel_interface.version := 1;
  xdg_toplevel_interface.method_count := 14;
  xdg_toplevel_interface.methods := @XdgToplevelMethods[0];
  xdg_toplevel_interface.event_count := 2;
  xdg_toplevel_interface.events := @XdgToplevelEvents[0];
end;

function RegistryBind(ARegistry: Pwl_proxy; AName: cuint32;
  AIface: Pwl_interface; AVersion: cuint32): Pwl_proxy;
var
  Args: array[0..3] of Twl_argument;
begin
  FillChar(Args, SizeOf(Args), 0);
  Args[0].u := AName;
  Args[1].s := AIface^.name;
  Args[2].u := AVersion;
  Args[3].n := 0;
  Result := wl_proxy_marshal_array_constructor_versioned(
    ARegistry, WL_REGISTRY_BIND, @Args[0], AIface, AVersion
  );
end;

procedure OnOutputGeometry(data: Pointer; output: Pwl_proxy;
  x, y, physical_width, physical_height, subpixel: cint32;
  make, model: PChar; transform: cint32); cdecl;
begin
end;

procedure OnOutputMode(data: Pointer; output: Pwl_proxy;
  flags: cuint32; width, height, refresh: cint32); cdecl;
begin
  // WL_OUTPUT_MODE_CURRENT = 1
  if ((flags and 1) <> 0) and (width > 0) and (height > 0) then
  begin
    GOutputWidth := Integer(width);
    GOutputHeight := Integer(height);
  end;
end;

procedure OnOutputDone(data: Pointer; output: Pwl_proxy); cdecl;
begin
end;

procedure OnOutputScale(data: Pointer; output: Pwl_proxy; factor: cint32); cdecl;
begin
  if factor > 0 then
    GOutputScale := Integer(factor);
end;

procedure OnRegistryGlobal(data: Pointer; registry: Pwl_proxy; name: cuint32;
  iface: PChar; version: cuint32); cdecl;
var
  Ver: cuint32;
begin
  if iface = nil then Exit;
  if StrComp(iface, 'wl_compositor') = 0 then
  begin
    if version > 4 then Ver := 4 else Ver := version;
    GWLCompositorVer := Ver;
    GWLCompositor := RegistryBind(registry, name, wl_compositor_interface, Ver);
  end
  else if (StrComp(iface, 'wl_output') = 0) and (GWLOutput = nil) then
  begin
    if version > 2 then Ver := 2 else Ver := version;
    GWLOutput := RegistryBind(registry, name, wl_output_interface, Ver);
    if GWLOutput <> nil then
    begin
      GOutputListener.geometry := @OnOutputGeometry;
      GOutputListener.mode := @OnOutputMode;
      GOutputListener.done := @OnOutputDone;
      GOutputListener.scale := @OnOutputScale;
      wl_proxy_add_listener(GWLOutput, @GOutputListener, nil);
    end;
  end
  else if StrComp(iface, 'zwlr_layer_shell_v1') = 0 then
  begin
    if version > 4 then Ver := 4 else Ver := version;
    GWLLayerShell := RegistryBind(registry, name, @zwlr_layer_shell_v1_interface, Ver);
  end
  else if StrComp(iface, 'xdg_wm_base') = 0 then
  begin
    // Bind version 1 so Mutter only emits v1 configure/close events matching our struct
    GWLXdgWmBase := RegistryBind(registry, name, @xdg_wm_base_interface, 1);
  end;
end;

procedure OnRegistryGlobalRemove(data: Pointer; registry: Pwl_proxy; name: cuint32); cdecl;
begin
end;

procedure OnLayerSurfaceConfigure(data: Pointer; layer_surface: Pwl_proxy;
  serial, width, height: cuint32); cdecl;
var
  Args: array[0..0] of Twl_argument;
begin
  FillChar(Args, SizeOf(Args), 0);
  Args[0].u := serial;
  wl_proxy_marshal_array(layer_surface, ZWLR_LAYER_SURFACE_ACK_CONFIGURE, @Args[0]);

  if width > 0 then GConfiguredWidth := Integer(width);
  if height > 0 then GConfiguredHeight := Integer(height);
  GConfigured := True;
  if GWLEglWin <> nil then
    wl_egl_window_resize(GWLEglWin, GConfiguredWidth, GConfiguredHeight, 0, 0);
end;

procedure OnLayerSurfaceClosed(data: Pointer; layer_surface: Pwl_proxy); cdecl;
begin
  if GLastError = '' then
    GLastError := 'Compositor closed zwlr_layer_surface_v1';
  GClosedRequested := True;
end;

procedure OnXdgWmBasePing(data: Pointer; wm_base: Pwl_proxy; serial: cuint32); cdecl;
var
  Args: array[0..0] of Twl_argument;
begin
  FillChar(Args, SizeOf(Args), 0);
  Args[0].u := serial;
  wl_proxy_marshal_array(wm_base, XDG_WM_BASE_PONG, @Args[0]);
  if (GWLDisplay <> nil) and Assigned(wl_display_flush) then
    wl_display_flush(GWLDisplay);
end;

procedure OnXdgToplevelConfigure(data: Pointer; toplevel: Pwl_proxy;
  width, height: cint32; states: Pointer); cdecl;
begin
  GPendingXdgW := Integer(width);
  GPendingXdgH := Integer(height);
end;

procedure OnXdgToplevelClose(data: Pointer; toplevel: Pwl_proxy); cdecl;
begin
  if GLastError = '' then
    GLastError := 'Compositor sent xdg_toplevel.close';
  GClosedRequested := True;
end;

procedure OnXdgSurfaceConfigure(data: Pointer; xdg_surface: Pwl_proxy;
  serial: cuint32); cdecl;
var
  Args: array[0..0] of Twl_argument;
  OldW, OldH, NewW, NewH: Integer;
begin
  FillChar(Args, SizeOf(Args), 0);
  Args[0].u := serial;
  wl_proxy_marshal_array(xdg_surface, XDG_SURFACE_ACK_CONFIGURE, @Args[0]);
  if (GWLDisplay <> nil) and Assigned(wl_display_flush) then
    wl_display_flush(GWLDisplay);

  OldW := GConfiguredWidth;
  OldH := GConfiguredHeight;
  if (GPendingXdgW > 0) and (GPendingXdgH > 0) then
  begin
    NewW := GPendingXdgW * GBufferScale;
    NewH := GPendingXdgH * GBufferScale;
  end
  else if (GOutputWidth > 0) and (GOutputHeight > 0) then
  begin
    if (GOutputScale > 1) and (GBufferScale = 1) then
    begin
      NewW := GOutputWidth div GOutputScale;
      NewH := GOutputHeight div GOutputScale;
    end
    else
    begin
      NewW := GOutputWidth;
      NewH := GOutputHeight;
    end;
  end
  else
  begin
    NewW := GConfiguredWidth;
    NewH := GConfiguredHeight;
  end;
  GPendingXdgW := 0;
  GPendingXdgH := 0;

  if GBufferScale > 1 then
  begin
    NewW := (NewW div GBufferScale) * GBufferScale;
    NewH := (NewH div GBufferScale) * GBufferScale;
  end;
  if (NewW > 0) and (NewH > 0) then
  begin
    GConfiguredWidth := NewW;
    GConfiguredHeight := NewH;
  end;
  GConfigured := True;
  if (GWLEglWin <> nil) and ((GConfiguredWidth <> OldW) or (GConfiguredHeight <> OldH)) then
    wl_egl_window_resize(GWLEglWin, GConfiguredWidth, GConfiguredHeight, 0, 0);
end;

function InitWaylandBackgroundSurface(out AWidth, AHeight: Integer): Boolean;
const
  EGL_OPENGL_API = $30A2;
  CfgAttribsOpaque: array[0..12] of Integer = (
    $3033, $0004, // EGL_SURFACE_TYPE = EGL_WINDOW_BIT
    $3040, $0008, // EGL_RENDERABLE_TYPE = EGL_OPENGL_BIT
    $3024, 8,     // EGL_RED_SIZE
    $3023, 8,     // EGL_GREEN_SIZE
    $3022, 8,     // EGL_BLUE_SIZE
    $3021, 0,     // EGL_ALPHA_SIZE = 0 (prefer opaque XRGB8888 surface)
    $3038         // EGL_NONE
  );
  CfgAttribs: array[0..10] of Integer = (
    $3033, $0004, // EGL_SURFACE_TYPE = EGL_WINDOW_BIT
    $3040, $0008, // EGL_RENDERABLE_TYPE = EGL_OPENGL_BIT
    $3024, 8,     // EGL_RED_SIZE
    $3023, 8,     // EGL_GREEN_SIZE
    $3022, 8,     // EGL_BLUE_SIZE
    $3038         // EGL_NONE
  );
  CtxAttribs: array[0..4] of Integer = (
    $3098, 3,     // EGL_CONTEXT_MAJOR_VERSION = 3
    $30FB, 3,     // EGL_CONTEXT_MINOR_VERSION = 3
    $3038         // EGL_NONE
  );
var
  Cfg: TEGLConfig;
  NumCfg: Integer;
  Args: array[0..4] of Twl_argument;
  EmptyRegion: Pwl_proxy;
  ExtState: TGnomeExtState;
  ExtDetail: string;

  function LoadSym(ALib: TLibHandle; const AName: PChar): Pointer;
  begin
    Result := GetProcedureAddress(ALib, AName);
  end;

begin
  Result := False;
  GLastError := '';
  GWLActiveMode := '';
  GWLCompositorVer := 1;
  GConfigured := False;
  GClosedRequested := False;
  GConfiguredWidth := 1920;
  GConfiguredHeight := 1080;
  GOutputWidth := 0;
  GOutputHeight := 0;
  GOutputScale := 1;
  GBufferScale := 1;
  GPendingXdgW := 0;
  GPendingXdgH := 0;

  if Trim(GetEnvironmentVariable('WAYLAND_DISPLAY')) = '' then
  begin
    GLastError := 'Not a Wayland session (WAYLAND_DISPLAY is empty)';
    Exit;
  end;

  LibWL := LoadLibrary('libwayland-client.so.0');
  LibWLEGL := LoadLibrary('libwayland-egl.so.1');
  LibEGL := LoadLibrary('libEGL.so.1');
  if (LibWL = NilHandle) or (LibWLEGL = NilHandle) or (LibEGL = NilHandle) then
  begin
    GLastError := 'Missing libwayland-client.so.0 / libwayland-egl.so.1 / libEGL.so.1';
    Exit;
  end;

  Pointer(wl_display_connect) := LoadSym(LibWL, 'wl_display_connect');
  Pointer(wl_display_disconnect) := LoadSym(LibWL, 'wl_display_disconnect');
  Pointer(wl_display_dispatch_pending) := LoadSym(LibWL, 'wl_display_dispatch_pending');
  Pointer(wl_display_flush) := LoadSym(LibWL, 'wl_display_flush');
  Pointer(wl_display_roundtrip) := LoadSym(LibWL, 'wl_display_roundtrip');
  Pointer(wl_display_get_error) := LoadSym(LibWL, 'wl_display_get_error');
  Pointer(wl_display_get_fd) := LoadSym(LibWL, 'wl_display_get_fd');
  Pointer(wl_display_prepare_read) := LoadSym(LibWL, 'wl_display_prepare_read');
  Pointer(wl_display_read_events) := LoadSym(LibWL, 'wl_display_read_events');
  Pointer(wl_display_cancel_read) := LoadSym(LibWL, 'wl_display_cancel_read');
  Pointer(wl_proxy_add_listener) := LoadSym(LibWL, 'wl_proxy_add_listener');
  Pointer(wl_proxy_destroy) := LoadSym(LibWL, 'wl_proxy_destroy');

  Pointer(wl_proxy_marshal_array) := LoadSym(LibWL, 'wl_proxy_marshal_array');
  Pointer(wl_proxy_marshal_array_constructor) := LoadSym(LibWL, 'wl_proxy_marshal_array_constructor');
  Pointer(wl_proxy_marshal_array_constructor_versioned) := LoadSym(LibWL, 'wl_proxy_marshal_array_constructor_versioned');

  wl_registry_interface := Pwl_interface(LoadSym(LibWL, 'wl_registry_interface'));
  wl_compositor_interface := Pwl_interface(LoadSym(LibWL, 'wl_compositor_interface'));
  wl_surface_interface := Pwl_interface(LoadSym(LibWL, 'wl_surface_interface'));
  wl_region_interface := Pwl_interface(LoadSym(LibWL, 'wl_region_interface'));
  wl_output_interface := Pwl_interface(LoadSym(LibWL, 'wl_output_interface'));

  Pointer(wl_egl_window_create) := LoadSym(LibWLEGL, 'wl_egl_window_create');
  Pointer(wl_egl_window_destroy) := LoadSym(LibWLEGL, 'wl_egl_window_destroy');
  Pointer(wl_egl_window_resize) := LoadSym(LibWLEGL, 'wl_egl_window_resize');

  Pointer(eglGetDisplay) := LoadSym(LibEGL, 'eglGetDisplay');
  Pointer(eglInitialize) := LoadSym(LibEGL, 'eglInitialize');
  Pointer(eglBindAPI) := LoadSym(LibEGL, 'eglBindAPI');
  Pointer(eglChooseConfig) := LoadSym(LibEGL, 'eglChooseConfig');
  Pointer(eglCreateContext) := LoadSym(LibEGL, 'eglCreateContext');
  Pointer(eglCreateWindowSurface) := LoadSym(LibEGL, 'eglCreateWindowSurface');
  Pointer(eglMakeCurrent) := LoadSym(LibEGL, 'eglMakeCurrent');
  Pointer(eglDestroySurface) := LoadSym(LibEGL, 'eglDestroySurface');
  Pointer(eglDestroyContext) := LoadSym(LibEGL, 'eglDestroyContext');
  Pointer(eglTerminate) := LoadSym(LibEGL, 'eglTerminate');
  Pointer(eglSwapInterval) := LoadSym(LibEGL, 'eglSwapInterval');
  Pointer(eglSwapBuffers) := LoadSym(LibEGL, 'eglSwapBuffers');
  Pointer(eglGetProcAddress) := LoadSym(LibEGL, 'eglGetProcAddress');

  if (not Assigned(wl_display_connect)) or (not Assigned(wl_display_disconnect)) or
     (not Assigned(wl_proxy_add_listener)) or (not Assigned(wl_proxy_destroy)) or
     (not Assigned(wl_proxy_marshal_array)) or (not Assigned(wl_proxy_marshal_array_constructor)) or
     (not Assigned(wl_proxy_marshal_array_constructor_versioned)) or
     (wl_registry_interface = nil) or (wl_compositor_interface = nil) or
     (wl_surface_interface = nil) or (wl_output_interface = nil) or
     (not Assigned(wl_egl_window_create)) or (not Assigned(eglGetDisplay)) or
     (not Assigned(eglGetProcAddress)) then
  begin
    GLastError := 'Incomplete Wayland / EGL symbol resolution';
    Exit;
  end;

  InitLayerShellInterfaces;
  InitXdgShellInterfaces;

  GWLDisplay := wl_display_connect(nil);
  if GWLDisplay = nil then
  begin
    GLastError := 'Failed to connect to Wayland display socket';
    Exit;
  end;

  FillChar(Args, SizeOf(Args), 0);
  Args[0].n := 0;
  GWLRegistry := wl_proxy_marshal_array_constructor(
    GWLDisplay, WL_DISPLAY_GET_REGISTRY, @Args[0], wl_registry_interface
  );
  if GWLRegistry = nil then
  begin
    GLastError := 'Failed to obtain wl_registry';
    ShutdownWaylandLayer;
    Exit;
  end;

  GRegistryListener.global := @OnRegistryGlobal;
  GRegistryListener.global_remove := @OnRegistryGlobalRemove;
  wl_proxy_add_listener(GWLRegistry, @GRegistryListener, nil);
  wl_display_roundtrip(GWLDisplay);

  if GWLCompositor = nil then
  begin
    GLastError := 'Wayland compositor did not expose wl_compositor';
    ShutdownWaylandLayer;
    Exit;
  end;

  if GWLLayerShell <> nil then
  begin
    FillChar(Args, SizeOf(Args), 0);
    Args[0].n := 0;
    GWLSurface := wl_proxy_marshal_array_constructor(
      GWLCompositor, WL_COMPOSITOR_CREATE_SURFACE, @Args[0], wl_surface_interface
    );
    if GWLSurface = nil then
    begin
      GLastError := 'Failed to create wl_surface';
      ShutdownWaylandLayer;
      Exit;
    end;

    FillChar(Args, SizeOf(Args), 0);
    Args[0].n := 0;
    Args[1].o := GWLSurface;
    Args[2].o := nil;
    Args[3].u := ZWLR_LAYER_SHELL_V1_LAYER_BACKGROUND;
    Args[4].s := PChar('wallcycle');
    GWLLayerSurface := wl_proxy_marshal_array_constructor(
      GWLLayerShell, ZWLR_LAYER_SHELL_GET_LAYER_SURFACE, @Args[0], @zwlr_layer_surface_v1_interface
    );
    if GWLLayerSurface = nil then
    begin
      GLastError := 'Failed to create zwlr_layer_surface_v1';
      ShutdownWaylandLayer;
      Exit;
    end;

    GLayerSurfaceListener.configure := @OnLayerSurfaceConfigure;
    GLayerSurfaceListener.closed := @OnLayerSurfaceClosed;
    wl_proxy_add_listener(GWLLayerSurface, @GLayerSurfaceListener, nil);

    FillChar(Args, SizeOf(Args), 0);
    Args[0].u := 0;
    Args[1].u := 0;
    wl_proxy_marshal_array(GWLLayerSurface, ZWLR_LAYER_SURFACE_SET_SIZE, @Args[0]);

    FillChar(Args, SizeOf(Args), 0);
    Args[0].u := ZWLR_LAYER_SURFACE_V1_ANCHOR_ALL;
    wl_proxy_marshal_array(GWLLayerSurface, ZWLR_LAYER_SURFACE_SET_ANCHOR, @Args[0]);

    FillChar(Args, SizeOf(Args), 0);
    Args[0].i := -1;
    wl_proxy_marshal_array(GWLLayerSurface, ZWLR_LAYER_SURFACE_SET_EXCLUSIVE_ZONE, @Args[0]);

    FillChar(Args, SizeOf(Args), 0);
    Args[0].u := 0;
    wl_proxy_marshal_array(GWLLayerSurface, ZWLR_LAYER_SURFACE_SET_KEYBOARD_INTERACTIVITY, @Args[0]);

    wl_proxy_marshal_array(GWLSurface, WL_SURFACE_COMMIT, nil);
    wl_display_roundtrip(GWLDisplay);
    GWLActiveMode := 'Wayland zwlr_layer_shell_v1';
  end
  else
  begin
    // Mutter / GNOME Shell omits zwlr_layer_shell_v1: probe installed GNOME extensions
    ExtState := DetectGnomeBackgroundExtension(ExtDetail);
    if (ExtState <> gesWallCycleEnabled) or (GWLXdgWmBase = nil) then
    begin
      case ExtState of
        gesWallCycleDisabled:
          GLastError := 'Compositor lacks zwlr_layer_shell_v1; ' + ExtDetail;
        gesHanabiEnabled:
          GLastError := 'Compositor lacks zwlr_layer_shell_v1; ' + ExtDetail;
        gesHidamariEnabled:
          GLastError := 'Compositor lacks zwlr_layer_shell_v1; ' + ExtDetail;
      else
        GLastError := 'Compositor does not expose zwlr_layer_shell_v1 (on GNOME Mutter, install & enable gnome-extension/wallcycle@nightranger73.github.io for 60 FPS OpenGL shaders)';
      end;
      ShutdownWaylandLayer;
      Exit;
    end;

    // Fetch wl_output mode/scale events before sizing the non-fullscreen toplevel
    if GWLOutput <> nil then
      wl_display_roundtrip(GWLDisplay);

    GXdgWmBaseListener.ping := @OnXdgWmBasePing;
    wl_proxy_add_listener(GWLXdgWmBase, @GXdgWmBaseListener, nil);

    FillChar(Args, SizeOf(Args), 0);
    Args[0].n := 0;
    GWLSurface := wl_proxy_marshal_array_constructor(
      GWLCompositor, WL_COMPOSITOR_CREATE_SURFACE, @Args[0], wl_surface_interface
    );
    if GWLSurface = nil then
    begin
      GLastError := 'Failed to create wl_surface for GNOME xdg_toplevel';
      ShutdownWaylandLayer;
      Exit;
    end;

    // Preserve native HiDPI sharpness when wl_compositor supports buffer_scale (v3+)
    // and output dimensions are exact multiples of the scale (Wayland invalid_size guard).
    if (GOutputScale > 1) and (GWLCompositorVer >= 3) and
       (GOutputWidth > 0) and (GOutputHeight > 0) and
       ((GOutputWidth mod GOutputScale) = 0) and
       ((GOutputHeight mod GOutputScale) = 0) then
    begin
      GBufferScale := GOutputScale;
      FillChar(Args, SizeOf(Args), 0);
      Args[0].i := GBufferScale;
      wl_proxy_marshal_array(GWLSurface, WL_SURFACE_SET_BUFFER_SCALE, @Args[0]);
    end
    else
      GBufferScale := 1;

    if (GOutputWidth > 0) and (GOutputHeight > 0) then
    begin
      if (GOutputScale > 1) and (GBufferScale = 1) then
      begin
        GConfiguredWidth := GOutputWidth div GOutputScale;
        GConfiguredHeight := GOutputHeight div GOutputScale;
      end
      else
      begin
        GConfiguredWidth := GOutputWidth;
        GConfiguredHeight := GOutputHeight;
      end;
    end;

    // Make the background surface click-through at the Wayland protocol level
    if wl_region_interface <> nil then
    begin
      FillChar(Args, SizeOf(Args), 0);
      Args[0].n := 0;
      EmptyRegion := wl_proxy_marshal_array_constructor(
        GWLCompositor, WL_COMPOSITOR_CREATE_REGION, @Args[0], wl_region_interface
      );
      if EmptyRegion <> nil then
      begin
        FillChar(Args, SizeOf(Args), 0);
        Args[0].o := EmptyRegion;
        wl_proxy_marshal_array(GWLSurface, WL_SURFACE_SET_INPUT_REGION, @Args[0]);
        wl_proxy_marshal_array(EmptyRegion, WL_REGION_DESTROY, nil);
        wl_proxy_destroy(EmptyRegion);
      end;
    end;

    FillChar(Args, SizeOf(Args), 0);
    Args[0].n := 0;
    Args[1].o := GWLSurface;
    GWLXdgSurface := wl_proxy_marshal_array_constructor(
      GWLXdgWmBase, XDG_WM_BASE_GET_XDG_SURFACE, @Args[0], @xdg_surface_interface
    );
    if GWLXdgSurface = nil then
    begin
      GLastError := 'Failed to create xdg_surface';
      ShutdownWaylandLayer;
      Exit;
    end;
    GXdgSurfaceListener.configure := @OnXdgSurfaceConfigure;
    wl_proxy_add_listener(GWLXdgSurface, @GXdgSurfaceListener, nil);

    FillChar(Args, SizeOf(Args), 0);
    Args[0].n := 0;
    GWLXdgToplevel := wl_proxy_marshal_array_constructor(
      GWLXdgSurface, XDG_SURFACE_GET_TOPLEVEL, @Args[0], @xdg_toplevel_interface
    );
    if GWLXdgToplevel = nil then
    begin
      GLastError := 'Failed to create xdg_toplevel';
      ShutdownWaylandLayer;
      Exit;
    end;
    GXdgToplevelListener.configure := @OnXdgToplevelConfigure;
    GXdgToplevelListener.close := @OnXdgToplevelClose;
    wl_proxy_add_listener(GWLXdgToplevel, @GXdgToplevelListener, nil);

    FillChar(Args, SizeOf(Args), 0);
    Args[0].s := PChar('wallcycle-gl-bg');
    wl_proxy_marshal_array(GWLXdgToplevel, XDG_TOPLEVEL_SET_APP_ID, @Args[0]);

    FillChar(Args, SizeOf(Args), 0);
    Args[0].s := PChar('WallCycle-GL-Background');
    wl_proxy_marshal_array(GWLXdgToplevel, XDG_TOPLEVEL_SET_TITLE, @Args[0]);

    // IMPORTANT: Never call set_fullscreen on GNOME Mutter! Fullscreen sets
    // global.display.get_monitor_in_fullscreen() = true, causing GNOME Shell to
    // hide its top bar and dock. Instead, keep a normal undecorated toplevel sized
    // from wl_output; the WallCycle GNOME extension reparents its actor into
    // Main.layoutManager._backgroundGroup and aligns it cleanly behind all bars.

    wl_proxy_marshal_array(GWLSurface, WL_SURFACE_COMMIT, nil);
    wl_display_roundtrip(GWLDisplay);
    if not GConfigured then
      wl_display_roundtrip(GWLDisplay);
    GWLActiveMode := 'GNOME Mutter xdg_toplevel + Extension';
  end;

  GEGLDisplay := eglGetDisplay(GWLDisplay);
  if (GEGLDisplay = nil) or (eglInitialize(GEGLDisplay, nil, nil) = 0) then
  begin
    GLastError := 'eglInitialize failed on Wayland display';
    ShutdownWaylandLayer;
    Exit;
  end;

  if eglBindAPI(EGL_OPENGL_API) = 0 then
  begin
    GLastError := 'eglBindAPI(EGL_OPENGL_API) failed';
    ShutdownWaylandLayer;
    Exit;
  end;

  NumCfg := 0;
  Cfg := nil;
  if (eglChooseConfig(GEGLDisplay, @CfgAttribsOpaque[0], @Cfg, 1, @NumCfg) = 0) or (NumCfg = 0) then
  begin
    NumCfg := 0;
    Cfg := nil;
    if (eglChooseConfig(GEGLDisplay, @CfgAttribs[0], @Cfg, 1, @NumCfg) = 0) or (NumCfg = 0) then
    begin
      GLastError := 'No compatible OpenGL EGL config found';
      ShutdownWaylandLayer;
      Exit;
    end;
  end;

  AWidth := GConfiguredWidth;
  AHeight := GConfiguredHeight;
  GWLEglWin := wl_egl_window_create(GWLSurface, AWidth, AHeight);
  if GWLEglWin = nil then
  begin
    GLastError := 'wl_egl_window_create returned nil';
    ShutdownWaylandLayer;
    Exit;
  end;

  GEGLSurface := eglCreateWindowSurface(GEGLDisplay, Cfg, GWLEglWin, nil);
  if GEGLSurface = nil then
  begin
    GLastError := 'eglCreateWindowSurface returned nil';
    ShutdownWaylandLayer;
    Exit;
  end;

  GEGLContext := eglCreateContext(GEGLDisplay, Cfg, nil, @CtxAttribs[0]);
  if GEGLContext = nil then
  begin
    GLastError := 'eglCreateContext (GL 3.3) returned nil';
    ShutdownWaylandLayer;
    Exit;
  end;

  if eglMakeCurrent(GEGLDisplay, GEGLSurface, GEGLSurface, GEGLContext) = 0 then
  begin
    GLastError := 'eglMakeCurrent failed';
    ShutdownWaylandLayer;
    Exit;
  end;

  // Swap interval 0 prevents eglSwapBuffers from blocking forever waiting for
  // wl_surface.frame when the display blanks, locks, or suspends. Frame rate
  // is paced cleanly by Sleep() inside TLiveWallpaperThread.
  if Assigned(eglSwapInterval) then
    eglSwapInterval(GEGLDisplay, 0);

  Load_GL_version_3_3();
  // On Wayland EGL, Load_GL_version_3_3 (glX-based) leaves pointers nil:
  // resolve all required OpenGL 3.3 Core entry points via eglGetProcAddress.
  if Pointer(glCreateShader) = nil then Pointer(glCreateShader) := eglGetProcAddress('glCreateShader');
  if Pointer(glShaderSource) = nil then Pointer(glShaderSource) := eglGetProcAddress('glShaderSource');
  if Pointer(glCompileShader) = nil then Pointer(glCompileShader) := eglGetProcAddress('glCompileShader');
  if Pointer(glGetShaderiv) = nil then Pointer(glGetShaderiv) := eglGetProcAddress('glGetShaderiv');
  if Pointer(glDeleteShader) = nil then Pointer(glDeleteShader) := eglGetProcAddress('glDeleteShader');
  if Pointer(glCreateProgram) = nil then Pointer(glCreateProgram) := eglGetProcAddress('glCreateProgram');
  if Pointer(glAttachShader) = nil then Pointer(glAttachShader) := eglGetProcAddress('glAttachShader');
  if Pointer(glLinkProgram) = nil then Pointer(glLinkProgram) := eglGetProcAddress('glLinkProgram');
  if Pointer(glDeleteProgram) = nil then Pointer(glDeleteProgram) := eglGetProcAddress('glDeleteProgram');
  if Pointer(glUseProgram) = nil then Pointer(glUseProgram) := eglGetProcAddress('glUseProgram');
  if Pointer(glGetUniformLocation) = nil then Pointer(glGetUniformLocation) := eglGetProcAddress('glGetUniformLocation');
  if Pointer(glUniform1i) = nil then Pointer(glUniform1i) := eglGetProcAddress('glUniform1i');
  if Pointer(glUniform1f) = nil then Pointer(glUniform1f) := eglGetProcAddress('glUniform1f');
  if Pointer(glUniform2f) = nil then Pointer(glUniform2f) := eglGetProcAddress('glUniform2f');
  if Pointer(glActiveTexture) = nil then Pointer(glActiveTexture) := eglGetProcAddress('glActiveTexture');
  if Pointer(glGenVertexArrays) = nil then Pointer(glGenVertexArrays) := eglGetProcAddress('glGenVertexArrays');
  if Pointer(glBindVertexArray) = nil then Pointer(glBindVertexArray) := eglGetProcAddress('glBindVertexArray');
  if Pointer(glDeleteVertexArrays) = nil then Pointer(glDeleteVertexArrays) := eglGetProcAddress('glDeleteVertexArrays');
  if Pointer(glGenBuffers) = nil then Pointer(glGenBuffers) := eglGetProcAddress('glGenBuffers');
  if Pointer(glBindBuffer) = nil then Pointer(glBindBuffer) := eglGetProcAddress('glBindBuffer');
  if Pointer(glBufferData) = nil then Pointer(glBufferData) := eglGetProcAddress('glBufferData');
  if Pointer(glDeleteBuffers) = nil then Pointer(glDeleteBuffers) := eglGetProcAddress('glDeleteBuffers');
  if Pointer(glEnableVertexAttribArray) = nil then Pointer(glEnableVertexAttribArray) := eglGetProcAddress('glEnableVertexAttribArray');
  if Pointer(glVertexAttribPointer) = nil then Pointer(glVertexAttribPointer) := eglGetProcAddress('glVertexAttribPointer');

  if (Pointer(glCreateShader) = nil) or (Pointer(glCreateProgram) = nil) or
     (Pointer(glGenVertexArrays) = nil) or (Pointer(glGenBuffers) = nil) or
     (Pointer(glActiveTexture) = nil) then
  begin
    GLastError := 'Failed to resolve OpenGL 3.3 Core entry points via eglGetProcAddress';
    ShutdownWaylandLayer;
    Exit;
  end;

  if Assigned(wl_display_get_error) and (wl_display_get_error(GWLDisplay) <> 0) then
  begin
    GLastError := Format('Wayland protocol error (%d) during surface init', [wl_display_get_error(GWLDisplay)]);
    ShutdownWaylandLayer;
    Exit;
  end;

  glViewport(0, 0, AWidth, AHeight);
  Result := True;
end;

function GetWaylandSurfaceSize(out AWidth, AHeight: Integer): Boolean;
begin
  AWidth := GConfiguredWidth;
  AHeight := GConfiguredHeight;
  Result := (GWLEglWin <> nil) and (AWidth > 0) and (AHeight > 0);
end;

function SwapWaylandEGLBuffers: Boolean;
begin
  Result := True;
  if (GEGLDisplay <> nil) and (GEGLSurface <> nil) then
  begin
    if eglSwapBuffers(GEGLDisplay, GEGLSurface) = 0 then
    begin
      if GLastError = '' then
        GLastError := 'eglSwapBuffers failed on Wayland surface';
      GClosedRequested := True;
      Exit(False);
    end;
  end;
  if (GWLDisplay <> nil) and Assigned(wl_display_flush) then
    wl_display_flush(GWLDisplay);
end;

function PlatformPollEvents: Boolean;
var
  Pfd: TPollFd;
  WlErr: cint;
begin
  if (GWLDisplay = nil) or GClosedRequested or (not Assigned(wl_display_dispatch_pending)) then
    Exit(False);

  if Assigned(wl_display_get_error) then
  begin
    WlErr := wl_display_get_error(GWLDisplay);
    if WlErr <> 0 then
    begin
      if GLastError = '' then
        GLastError := Format('Wayland protocol error (%d)', [WlErr]);
      GClosedRequested := True;
      Exit(False);
    end;
  end;

  if wl_display_dispatch_pending(GWLDisplay) < 0 then
  begin
    if GLastError = '' then
      GLastError := 'Wayland display disconnected during dispatch';
    GClosedRequested := True;
    Exit(False);
  end;

  if Assigned(wl_display_prepare_read) and Assigned(wl_display_read_events) and
     Assigned(wl_display_cancel_read) and Assigned(wl_display_get_fd) then
  begin
    if wl_display_prepare_read(GWLDisplay) = 0 then
    begin
      if Assigned(wl_display_flush) then
        wl_display_flush(GWLDisplay);
      Pfd.fd := wl_display_get_fd(GWLDisplay);
      Pfd.events := POLLIN or POLLERR or POLLHUP;
      Pfd.revents := 0;
      if (Pfd.fd >= 0) and (fpPoll(@Pfd, 1, 0) > 0) then
      begin
        if (Pfd.revents and (POLLERR or POLLHUP or POLLNVAL)) <> 0 then
        begin
          wl_display_cancel_read(GWLDisplay);
          if GLastError = '' then
            GLastError := 'Wayland socket closed (POLLHUP/POLLERR)';
          GClosedRequested := True;
          Exit(False);
        end;
        if (Pfd.revents and POLLIN) <> 0 then
          wl_display_read_events(GWLDisplay)
        else
          wl_display_cancel_read(GWLDisplay);
      end
      else
        wl_display_cancel_read(GWLDisplay);
    end;
    if wl_display_dispatch_pending(GWLDisplay) < 0 then
    begin
      if GLastError = '' then
        GLastError := 'Wayland display disconnected after event read';
      GClosedRequested := True;
      Exit(False);
    end;
  end
  else if Assigned(wl_display_get_fd) then
  begin
    Pfd.fd := wl_display_get_fd(GWLDisplay);
    Pfd.events := POLLERR or POLLHUP;
    Pfd.revents := 0;
    if (Pfd.fd >= 0) and (fpPoll(@Pfd, 1, 0) > 0) and
       ((Pfd.revents and (POLLERR or POLLHUP or POLLNVAL)) <> 0) then
    begin
      if GLastError = '' then
        GLastError := 'Wayland socket closed';
      GClosedRequested := True;
      Exit(False);
    end;
  end;

  Result := not GClosedRequested;
end;

procedure ShutdownWaylandLayer;
begin
  if (GEGLDisplay <> nil) and Assigned(eglMakeCurrent) then
    eglMakeCurrent(GEGLDisplay, nil, nil, nil);
  if (GEGLDisplay <> nil) and (GEGLContext <> nil) and Assigned(eglDestroyContext) then
    eglDestroyContext(GEGLDisplay, GEGLContext);
  if (GEGLDisplay <> nil) and (GEGLSurface <> nil) and Assigned(eglDestroySurface) then
    eglDestroySurface(GEGLDisplay, GEGLSurface);
  if (GEGLDisplay <> nil) and Assigned(eglTerminate) then
    eglTerminate(GEGLDisplay);
  GEGLContext := nil;
  GEGLSurface := nil;
  GEGLDisplay := nil;

  if (GWLEglWin <> nil) and Assigned(wl_egl_window_destroy) then
  begin
    wl_egl_window_destroy(GWLEglWin);
    GWLEglWin := nil;
  end;
  if (GWLXdgToplevel <> nil) and Assigned(wl_proxy_marshal_array) and Assigned(wl_proxy_destroy) then
  begin
    wl_proxy_marshal_array(GWLXdgToplevel, XDG_TOPLEVEL_DESTROY, nil);
    wl_proxy_destroy(GWLXdgToplevel);
    GWLXdgToplevel := nil;
  end;
  if (GWLXdgSurface <> nil) and Assigned(wl_proxy_marshal_array) and Assigned(wl_proxy_destroy) then
  begin
    wl_proxy_marshal_array(GWLXdgSurface, XDG_SURFACE_DESTROY, nil);
    wl_proxy_destroy(GWLXdgSurface);
    GWLXdgSurface := nil;
  end;
  if (GWLLayerSurface <> nil) and Assigned(wl_proxy_marshal_array) and Assigned(wl_proxy_destroy) then
  begin
    wl_proxy_marshal_array(GWLLayerSurface, ZWLR_LAYER_SURFACE_DESTROY, nil);
    wl_proxy_destroy(GWLLayerSurface);
    GWLLayerSurface := nil;
  end;
  if (GWLSurface <> nil) and Assigned(wl_proxy_marshal_array) and Assigned(wl_proxy_destroy) then
  begin
    wl_proxy_marshal_array(GWLSurface, WL_SURFACE_DESTROY, nil);
    wl_proxy_destroy(GWLSurface);
    GWLSurface := nil;
  end;
  if (GWLXdgWmBase <> nil) and Assigned(wl_proxy_marshal_array) and Assigned(wl_proxy_destroy) then
  begin
    wl_proxy_marshal_array(GWLXdgWmBase, XDG_WM_BASE_DESTROY, nil);
    wl_proxy_destroy(GWLXdgWmBase);
    GWLXdgWmBase := nil;
  end;
  if (GWLRegistry <> nil) and Assigned(wl_proxy_destroy) then
  begin
    wl_proxy_destroy(GWLRegistry);
    GWLRegistry := nil;
  end;
  if (GWLOutput <> nil) and Assigned(wl_proxy_destroy) then
  begin
    wl_proxy_destroy(GWLOutput);
    GWLOutput := nil;
  end;
  if (GWLCompositor <> nil) and Assigned(wl_proxy_destroy) then
  begin
    wl_proxy_destroy(GWLCompositor);
    GWLCompositor := nil;
  end;
  if (GWLLayerShell <> nil) and Assigned(wl_proxy_destroy) then
  begin
    wl_proxy_destroy(GWLLayerShell);
    GWLLayerShell := nil;
  end;
  if (GWLDisplay <> nil) and Assigned(wl_display_disconnect) then
  begin
    wl_display_disconnect(GWLDisplay);
    GWLDisplay := nil;
  end;
  GWLActiveMode := '';
  GWLCompositorVer := 1;
  GOutputWidth := 0;
  GOutputHeight := 0;
  GOutputScale := 1;
  GBufferScale := 1;
  GPendingXdgW := 0;
  GPendingXdgH := 0;
end;
{$ENDIF}

end.
