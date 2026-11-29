unit uWinWallpaper;

{$mode objfpc}{$H+}

interface

{$IFDEF WINDOWS}
uses
  Windows, SysUtils, GL, GLExt;

function InitWindowsWorkerWSurface(out AWidth, AHeight: Integer): Boolean;
function GetWindowsSurfaceSize(out AWidth, AHeight: Integer): Boolean;
function GetWinWallpaperLastError: string;
function GetWinWallpaperModeInfo: string;
function ConsumeWindowsRedrawFlag: Boolean;
procedure SwapWindowsGLBuffers;
function PlatformPollEvents: Boolean;
procedure ShutdownWindowsWorkerW;
{$ENDIF}

implementation

{$IFDEF WINDOWS}
const
  WM_SPAWN_WORKER = $052C;
  WALL_WS_EX_LAYERED = $00080000;
  WALL_WS_EX_NOREDIRECTIONBITMAP = $00200000;
  WALL_LWA_ALPHA = $00000002;
  WGL_CONTEXT_MAJOR_VERSION_ARB = $2091;
  WGL_CONTEXT_MINOR_VERSION_ARB = $2092;
  WGL_CONTEXT_PROFILE_MASK_ARB  = $9126;
  WGL_CONTEXT_CORE_PROFILE_BIT_ARB = $00000001;

type
  TwglCreateContextAttribsARB = function(hDC: HDC; hShareContext: HGLRC;
    attribList: PInteger): HGLRC; stdcall;
  TwglSwapIntervalEXT = function(interval: Integer): BOOL; stdcall;
  TSetLayeredWindowAttributesFn = function(hwnd: HWND; crKey: COLORREF;
    bAlpha: Byte; dwFlags: DWORD): BOOL; stdcall;

var
  GWorkerW: HWND = 0;
  GShellParent: HWND = 0;
  GShellView: HWND = 0;
  GHostWnd: HWND = 0;
  GHDC: HDC = 0;
  GHRC: HGLRC = 0;
  GGLModule: HMODULE = 0;
  GLastError: string = '';
  GModeInfo: string = '';
  GIsRaisedDesktop: Boolean = False;
  GNeedsRedraw: LongInt = 0;
  GPrevLocX: Integer = 0;
  GPrevLocY: Integer = 0;
  GPrevW: Integer = 0;
  GPrevH: Integer = 0;

function GetWinWallpaperLastError: string;
begin
  Result := GLastError;
end;

function GetWinWallpaperModeInfo: string;
begin
  Result := GModeInfo;
end;

function ConsumeWindowsRedrawFlag: Boolean;
begin
  Result := InterlockedExchange(GNeedsRedraw, 0) <> 0;
end;

procedure ApplyLayeredOpaqueAttr(Wnd: HWND);
var
  UserMod: HMODULE;
  SetLayeredFn: TSetLayeredWindowAttributesFn;
begin
  if Wnd = 0 then Exit;
  UserMod := GetModuleHandle('user32.dll');
  if UserMod = 0 then Exit;
  Pointer(SetLayeredFn) := GetProcAddress(UserMod, 'SetLayeredWindowAttributes');
  if Assigned(SetLayeredFn) then
    SetLayeredFn(Wnd, 0, 255, WALL_LWA_ALPHA);
end;

function EnumWindowsProc(Wnd: HWND; lParam: LPARAM): BOOL; stdcall;
var
  SV, Sibling, FallbackSibling: HWND;
  R: TRect;
begin
  SV := FindWindowEx(Wnd, 0, 'SHELLDLL_DefView', nil);
  if SV <> 0 then
  begin
    GShellParent := Wnd;
    GShellView := SV;
    FallbackSibling := 0;
    Sibling := FindWindowEx(0, Wnd, 'WorkerW', nil);
    while Sibling <> 0 do
    begin
      if FallbackSibling = 0 then
        FallbackSibling := Sibling;
      if GetWindowRect(Sibling, R) and
         ((R.Right - R.Left) >= 320) and ((R.Bottom - R.Top) >= 200) then
      begin
        GWorkerW := Sibling;
        Exit(False);
      end;
      Sibling := FindWindowEx(0, Sibling, 'WorkerW', nil);
    end;
    if FallbackSibling <> 0 then
    begin
      GWorkerW := FallbackSibling;
      Exit(False);
    end;
  end;
  Result := True;
end;

function WndProc(Wnd: HWND; Msg: UINT; wParam: WPARAM; lParam: LPARAM): LRESULT; stdcall;
begin
  case Msg of
    WM_ERASEBKGND: Exit(1);
    WM_PAINT:
      begin
        ValidateRect(Wnd, nil);
        InterlockedExchange(GNeedsRedraw, 1);
        Exit(0);
      end;
    WM_WINDOWPOSCHANGED:
      begin
        InterlockedExchange(GNeedsRedraw, 1);
      end;
    WM_MOUSEACTIVATE: Exit(3); // MA_NOACTIVATE
    WM_NCHITTEST: Exit(-1);    // HTTRANSPARENT
    WM_DESTROY:
      begin
        PostQuitMessage(0);
        Exit(0);
      end;
  end;
  Result := DefWindowProc(Wnd, Msg, wParam, lParam);
end;

function ResolveWinGLProc(const AName: PChar): Pointer;
var
  P: Pointer;
begin
  P := wglGetProcAddress(AName);
  // Per Microsoft WGL spec, invalid proc addresses can be 0, 1, 2, 3, or -1
  if (P = nil) or (PtrUInt(P) <= 3) or (PtrInt(P) = -1) then
  begin
    if GGLModule = 0 then
      GGLModule := GetModuleHandle('opengl32.dll');
    if GGLModule <> 0 then
      P := GetProcAddress(GGLModule, AName)
    else
      P := nil;
  end;
  Result := P;
end;

procedure ResolveRequiredGL33Procs;
begin
  Load_GL_version_3_3();
  if Pointer(glCreateShader) = nil then Pointer(glCreateShader) := ResolveWinGLProc('glCreateShader');
  if Pointer(glShaderSource) = nil then Pointer(glShaderSource) := ResolveWinGLProc('glShaderSource');
  if Pointer(glCompileShader) = nil then Pointer(glCompileShader) := ResolveWinGLProc('glCompileShader');
  if Pointer(glGetShaderiv) = nil then Pointer(glGetShaderiv) := ResolveWinGLProc('glGetShaderiv');
  if Pointer(glDeleteShader) = nil then Pointer(glDeleteShader) := ResolveWinGLProc('glDeleteShader');
  if Pointer(glCreateProgram) = nil then Pointer(glCreateProgram) := ResolveWinGLProc('glCreateProgram');
  if Pointer(glAttachShader) = nil then Pointer(glAttachShader) := ResolveWinGLProc('glAttachShader');
  if Pointer(glLinkProgram) = nil then Pointer(glLinkProgram) := ResolveWinGLProc('glLinkProgram');
  if Pointer(glDeleteProgram) = nil then Pointer(glDeleteProgram) := ResolveWinGLProc('glDeleteProgram');
  if Pointer(glUseProgram) = nil then Pointer(glUseProgram) := ResolveWinGLProc('glUseProgram');
  if Pointer(glGetUniformLocation) = nil then Pointer(glGetUniformLocation) := ResolveWinGLProc('glGetUniformLocation');
  if Pointer(glUniform1i) = nil then Pointer(glUniform1i) := ResolveWinGLProc('glUniform1i');
  if Pointer(glUniform1f) = nil then Pointer(glUniform1f) := ResolveWinGLProc('glUniform1f');
  if Pointer(glUniform2f) = nil then Pointer(glUniform2f) := ResolveWinGLProc('glUniform2f');
  if Pointer(glActiveTexture) = nil then Pointer(glActiveTexture) := ResolveWinGLProc('glActiveTexture');
  if Pointer(glGenVertexArrays) = nil then Pointer(glGenVertexArrays) := ResolveWinGLProc('glGenVertexArrays');
  if Pointer(glBindVertexArray) = nil then Pointer(glBindVertexArray) := ResolveWinGLProc('glBindVertexArray');
  if Pointer(glDeleteVertexArrays) = nil then Pointer(glDeleteVertexArrays) := ResolveWinGLProc('glDeleteVertexArrays');
  if Pointer(glGenBuffers) = nil then Pointer(glGenBuffers) := ResolveWinGLProc('glGenBuffers');
  if Pointer(glBindBuffer) = nil then Pointer(glBindBuffer) := ResolveWinGLProc('glBindBuffer');
  if Pointer(glBufferData) = nil then Pointer(glBufferData) := ResolveWinGLProc('glBufferData');
  if Pointer(glDeleteBuffers) = nil then Pointer(glDeleteBuffers) := ResolveWinGLProc('glDeleteBuffers');
  if Pointer(glEnableVertexAttribArray) = nil then Pointer(glEnableVertexAttribArray) := ResolveWinGLProc('glEnableVertexAttribArray');
  if Pointer(glVertexAttribPointer) = nil then Pointer(glVertexAttribPointer) := ResolveWinGLProc('glVertexAttribPointer');
end;

function ComputeHostBounds(out LocX, LocY, W, H: Integer): Boolean;
var
  VirtX, VirtY: Integer;
  Pt: TPoint;
  ParentTarget: HWND;
begin
  VirtX := GetSystemMetrics(SM_XVIRTUALSCREEN);
  VirtY := GetSystemMetrics(SM_YVIRTUALSCREEN);
  W := GetSystemMetrics(SM_CXVIRTUALSCREEN);
  H := GetSystemMetrics(SM_CYVIRTUALSCREEN);
  if W <= 0 then
  begin
    VirtX := 0;
    VirtY := 0;
    W := GetSystemMetrics(SM_CXSCREEN);
  end;
  if H <= 0 then
    H := GetSystemMetrics(SM_CYSCREEN);
  if W <= 0 then W := 1920;
  if H <= 0 then H := 1080;

  if GHostWnd <> 0 then
    ParentTarget := GetParent(GHostWnd)
  else
    ParentTarget := GWorkerW;

  Pt.X := VirtX;
  Pt.Y := VirtY;
  if ParentTarget <> 0 then
    ScreenToClient(ParentTarget, Pt);
  LocX := Pt.X;
  LocY := Pt.Y;
  Result := (W > 0) and (H > 0);
end;

function InitWindowsWorkerWSurface(out AWidth, AHeight: Integer): Boolean;
var
  Progman, HostParent, ChildWorker, ShellInProgman, InsertAfterWnd: HWND;
  DummyRes: DWORD_PTR;
  ProgmanExStyle, ExStyle: DWORD;
  WC: WNDCLASSEX;
  PFD: PIXELFORMATDESCRIPTOR;
  PixFmt, LocX, LocY, Retry: Integer;
  TempRC, CoreRC: HGLRC;
  CreateAttribs: TwglCreateContextAttribsARB;
  SwapInt: TwglSwapIntervalEXT;
  Attribs: array[0..6] of Integer;
  AttachBehindShellView, UseLayered: Boolean;
  RendererPtr: PAnsiChar;
  RendererStr, ModeTag: string;
begin
  Result := False;
  GLastError := '';
  GModeInfo := '';
  GIsRaisedDesktop := False;
  GWorkerW := 0;
  GShellParent := 0;
  GShellView := 0;
  GHostWnd := 0;
  GHDC := 0;
  GHRC := 0;
  GPrevLocX := 0;
  GPrevLocY := 0;
  GPrevW := 0;
  GPrevH := 0;

  Progman := FindWindow('Progman', nil);
  if Progman = 0 then
  begin
    GLastError := 'Progman desktop window not found';
    Exit;
  end;

  // Trigger Explorer to spawn desktop WorkerW (Win 10 + Win 11 22H2/23H2/24H2+)
  SendMessageTimeout(Progman, WM_SPAWN_WORKER, $000D, $0001, SMTO_NORMAL, 1000, @DummyRes);

  ProgmanExStyle := DWORD(GetWindowLong(Progman, GWL_EXSTYLE));
  ShellInProgman := FindWindowEx(Progman, 0, 'SHELLDLL_DefView', nil);
  ChildWorker := FindWindowEx(Progman, 0, 'WorkerW', nil);
  GIsRaisedDesktop := ((ProgmanExStyle and WALL_WS_EX_NOREDIRECTIONBITMAP) <> 0) or
                      ((ShellInProgman <> 0) and (ChildWorker <> 0));

  AttachBehindShellView := False;
  InsertAfterWnd := 0;
  UseLayered := False;
  ModeTag := 'WorkerW Classic';

  if GIsRaisedDesktop then
  begin
    // Windows 11 24H2+ Raised Desktop: Progman owns WS_EX_NOREDIRECTIONBITMAP,
    // SHELLDLL_DefView, and a child WorkerW rendering the system wallpaper.
    // Do NOT search top-level WorkerW siblings (can latch onto hidden auxiliary WorkerW).
    HostParent := Progman;
    GWorkerW := Progman;
    GShellParent := Progman;
    GShellView := ShellInProgman;
    UseLayered := (ProgmanExStyle and WALL_WS_EX_NOREDIRECTIONBITMAP) <> 0;
    AttachBehindShellView := True;
    if GShellView <> 0 then
      InsertAfterWnd := GShellView
    else
      InsertAfterWnd := HWND_TOP;
    if UseLayered then
      ModeTag := 'Progman Raised (NoRedir+Layered)'
    else
      ModeTag := 'Progman Raised';
  end
  else
  begin
    SendMessageTimeout(Progman, WM_SPAWN_WORKER, 0, 0, SMTO_NORMAL, 1000, @DummyRes);
    for Retry := 0 to 3 do
    begin
      EnumWindows(@EnumWindowsProc, 0);
      if GWorkerW <> 0 then Break;
      Sleep(60);
    end;

    if GWorkerW <> 0 then
    begin
      // Classic Windows 10 / 11 <= 23H2 sibling WorkerW behind SHELLDLL_DefView
      HostParent := GWorkerW;
      ShowWindow(HostParent, SW_SHOWNA);
      ModeTag := 'WorkerW Classic';
    end
    else
    begin
      // Single-Progman fallback (no top-level sibling WorkerW spawned)
      HostParent := Progman;
      GWorkerW := Progman;
      ChildWorker := FindWindowEx(Progman, 0, 'WorkerW', nil);
      ShellInProgman := FindWindowEx(Progman, 0, 'SHELLDLL_DefView', nil);
      if (GShellParent = Progman) and (GShellView <> 0) then
      begin
        AttachBehindShellView := True;
        InsertAfterWnd := GShellView;
        UseLayered := (ProgmanExStyle and WALL_WS_EX_NOREDIRECTIONBITMAP) <> 0;
        ModeTag := 'Progman Direct';
      end
      else if ShellInProgman <> 0 then
      begin
        GShellParent := Progman;
        GShellView := ShellInProgman;
        AttachBehindShellView := True;
        InsertAfterWnd := GShellView;
        UseLayered := (ProgmanExStyle and WALL_WS_EX_NOREDIRECTIONBITMAP) <> 0;
        ModeTag := 'Progman Direct';
      end
      else if ChildWorker <> 0 then
      begin
        HostParent := ChildWorker;
        GWorkerW := ChildWorker;
        ShowWindow(HostParent, SW_SHOWNA);
        ModeTag := 'Progman Child WorkerW';
      end
      else
      begin
        GLastError := 'WorkerW / Progman SHELLDLL_DefView hierarchy not found';
        Exit;
      end;
    end;
  end;

  ComputeHostBounds(LocX, LocY, AWidth, AHeight);

  FillChar(WC, SizeOf(WC), 0);
  WC.cbSize := SizeOf(WC);
  WC.style := CS_OWNDC;
  WC.lpfnWndProc := @WndProc;
  WC.hInstance := HInstance;
  WC.hbrBackground := 0;
  WC.lpszClassName := 'WallCycle_GLWorkerSurface';
  RegisterClassEx(WC);

  ExStyle := WS_EX_NOACTIVATE or WS_EX_TOOLWINDOW;
  if UseLayered then
    ExStyle := ExStyle or WALL_WS_EX_LAYERED;

  GHostWnd := CreateWindowEx(
    ExStyle,
    'WallCycle_GLWorkerSurface',
    'WallCycleGL',
    WS_CHILD or WS_VISIBLE or WS_CLIPSIBLINGS,
    LocX, LocY, AWidth, AHeight,
    HostParent, 0, HInstance, nil
  );
  if GHostWnd = 0 then
  begin
    GLastError := 'CreateWindowEx child of desktop layer failed (Err=' + IntToStr(GetLastError) + ')';
    Exit;
  end;

  if UseLayered then
    ApplyLayeredOpaqueAttr(GHostWnd);

  ComputeHostBounds(LocX, LocY, AWidth, AHeight);
  GPrevLocX := LocX;
  GPrevLocY := LocY;
  GPrevW := AWidth;
  GPrevH := AHeight;

  if AttachBehindShellView then
    SetWindowPos(GHostWnd, InsertAfterWnd, LocX, LocY, AWidth, AHeight, SWP_NOACTIVATE or SWP_SHOWWINDOW)
  else
    SetWindowPos(GHostWnd, 0, LocX, LocY, AWidth, AHeight, SWP_NOZORDER or SWP_NOACTIVATE or SWP_SHOWWINDOW);

  GHDC := GetDC(GHostWnd);
  FillChar(PFD, SizeOf(PFD), 0);
  PFD.nSize := SizeOf(PFD);
  PFD.nVersion := 1;
  PFD.dwFlags := PFD_DRAW_TO_WINDOW or PFD_SUPPORT_OPENGL or PFD_DOUBLEBUFFER;
  PFD.iPixelType := PFD_TYPE_RGBA;
  PFD.cColorBits := 32;
  PFD.cAlphaBits := 8;
  PFD.iLayerType := PFD_MAIN_PLANE;

  PixFmt := ChoosePixelFormat(GHDC, @PFD);
  if (PixFmt = 0) or (not SetPixelFormat(GHDC, PixFmt, @PFD)) then
  begin
    GLastError := 'ChoosePixelFormat / SetPixelFormat failed';
    ShutdownWindowsWorkerW;
    Exit;
  end;

  TempRC := wglCreateContext(GHDC);
  if (TempRC = 0) or (not wglMakeCurrent(GHDC, TempRC)) then
  begin
    GLastError := 'wglCreateContext / wglMakeCurrent failed';
    if TempRC <> 0 then wglDeleteContext(TempRC);
    ShutdownWindowsWorkerW;
    Exit;
  end;

  GHRC := TempRC;
  Pointer(CreateAttribs) := wglGetProcAddress('wglCreateContextAttribsARB');
  if Assigned(CreateAttribs) then
  begin
    Attribs[0] := WGL_CONTEXT_MAJOR_VERSION_ARB; Attribs[1] := 3;
    Attribs[2] := WGL_CONTEXT_MINOR_VERSION_ARB; Attribs[3] := 3;
    Attribs[4] := WGL_CONTEXT_PROFILE_MASK_ARB;  Attribs[5] := WGL_CONTEXT_CORE_PROFILE_BIT_ARB;
    Attribs[6] := 0;
    CoreRC := CreateAttribs(GHDC, 0, @Attribs[0]);
    if (CoreRC <> 0) and wglMakeCurrent(GHDC, CoreRC) then
    begin
      wglDeleteContext(TempRC);
      GHRC := CoreRC;
    end
    else if CoreRC <> 0 then
      wglDeleteContext(CoreRC);
  end;

  ResolveRequiredGL33Procs;
  if (Pointer(glCreateShader) = nil) or (Pointer(glCreateProgram) = nil) or
     (Pointer(glGenVertexArrays) = nil) or (Pointer(glGenBuffers) = nil) or
     (Pointer(glActiveTexture) = nil) then
  begin
    GLastError := 'OpenGL 3.3 Core entry points not available in Windows GPU driver';
    ShutdownWindowsWorkerW;
    Exit;
  end;

  RendererStr := 'OpenGL 3.3';
  RendererPtr := PAnsiChar(glGetString(GL_RENDERER));
  if RendererPtr <> nil then
    RendererStr := Trim(string(RendererPtr));
  GModeInfo := ModeTag + ' | ' + RendererStr;

  Pointer(SwapInt) := wglGetProcAddress('wglSwapIntervalEXT');
  if Assigned(SwapInt) then
    SwapInt(0);

  glViewport(0, 0, AWidth, AHeight);
  Result := True;
end;

function GetWindowsSurfaceSize(out AWidth, AHeight: Integer): Boolean;
var
  LocX, LocY: Integer;
  BoundsChanged, ZOrderFix, NeedShow: Boolean;
  SwpFlags: UINT;
begin
  Result := False;
  if (GHostWnd = 0) or (not IsWindow(GHostWnd)) then Exit;
  if not ComputeHostBounds(LocX, LocY, AWidth, AHeight) then Exit;
  Result := True;

  BoundsChanged := (LocX <> GPrevLocX) or (LocY <> GPrevLocY) or
                   (AWidth <> GPrevW) or (AHeight <> GPrevH);
  ZOrderFix := (GShellParent <> 0) and (GShellView <> 0) and
               (GetParent(GHostWnd) = GShellParent) and
               (GetWindow(GShellView, GW_HWNDNEXT) <> GHostWnd);
  NeedShow := not IsWindowVisible(GHostWnd);

  if BoundsChanged or ZOrderFix or NeedShow then
  begin
    GPrevLocX := LocX;
    GPrevLocY := LocY;
    GPrevW := AWidth;
    GPrevH := AHeight;
    SwpFlags := SWP_NOACTIVATE;
    if not BoundsChanged then
      SwpFlags := SwpFlags or SWP_NOMOVE or SWP_NOSIZE;
    if NeedShow then
      SwpFlags := SwpFlags or SWP_SHOWWINDOW;
    if (GShellParent <> 0) and (GShellView <> 0) and (GetParent(GHostWnd) = GShellParent) then
      SetWindowPos(GHostWnd, GShellView, LocX, LocY, AWidth, AHeight, SwpFlags)
    else
      SetWindowPos(GHostWnd, 0, LocX, LocY, AWidth, AHeight, SwpFlags or SWP_NOZORDER);
    InterlockedExchange(GNeedsRedraw, 1);
  end;
end;

procedure SwapWindowsGLBuffers;
begin
  if GHDC <> 0 then
    SwapBuffers(GHDC);
end;

function PlatformPollEvents: Boolean;
var
  Msg: TMsg;
begin
  Result := (GHostWnd <> 0) and IsWindow(GHostWnd);
  if not Result then Exit;
  while PeekMessage(Msg, 0, 0, 0, PM_REMOVE) do
  begin
    if Msg.message = WM_QUIT then Exit(False);
    TranslateMessage(Msg);
    DispatchMessage(Msg);
  end;
end;

procedure ShutdownWindowsWorkerW;
begin
  wglMakeCurrent(0, 0);
  if GHRC <> 0 then
  begin
    wglDeleteContext(GHRC);
    GHRC := 0;
  end;
  if (GHDC <> 0) and (GHostWnd <> 0) then
  begin
    ReleaseDC(GHostWnd, GHDC);
    GHDC := 0;
  end;
  if GHostWnd <> 0 then
  begin
    DestroyWindow(GHostWnd);
    GHostWnd := 0;
  end;
  GIsRaisedDesktop := False;
  GWorkerW := 0;
  GShellParent := 0;
  GShellView := 0;
end;
{$ENDIF}

end.
