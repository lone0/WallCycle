unit uMacWallpaper;

{$mode objfpc}{$H+}
{$IFDEF DARWIN}
{$modeswitch objectivec1}
{$linkframework Cocoa}
{$linkframework OpenGL}
{$linkframework CoreGraphics}
{$ENDIF}

interface

{$IFDEF DARWIN}
uses
  CocoaAll, ctypes, dynlibs, SysUtils, Math, GL, GLExt;

procedure PrepareMacDesktopWindowOnMainThread;
function InitMacDesktopSurface(out AWidth, AHeight: Integer): Boolean;
function GetMacSurfaceSize(out AWidth, AHeight: Integer): Boolean;
function GetMacWallpaperLastError: string;
function GetMacWallpaperModeInfo: string;
function ConsumeMacRedrawFlag: Boolean;
procedure SwapMacGLBuffers;
function PlatformPollEvents: Boolean;
procedure ShutdownMacDesktopSurface;
{$ENDIF}

implementation

{$IFDEF DARWIN}
const
  kCGDesktopWindowLevelKey = 2;
  kCGLCPSwapInterval = 222;

  NSOpenGLPFAAllRenderers       = 1;
  NSOpenGLPFADoubleBuffer       = 5;
  NSOpenGLPFAColorSize          = 8;
  NSOpenGLPFAAlphaSize          = 11;
  NSOpenGLPFAAccelerated        = 73;
  NSOpenGLPFAOpenGLProfile      = 99;
  NSOpenGLProfileVersion3_2Core = $3200;
  NSOpenGLProfileVersion4_1Core = $4100;

type
  TCGLContextObj = Pointer;
  TCGWindowLevel = cint32;

  TMacScreenSurface = record
    Window: NSWindow;
    GLView: NSOpenGLView;
    GLContext: NSOpenGLContext;
    CGLContext: TCGLContextObj;
    SurfW: Integer;
    SurfH: Integer;
    VAO: GLuint;
    VBO: GLuint;
  end;

function CGWindowLevelForKey(key: cint32): TCGWindowLevel; cdecl; external;
function CGLSetCurrentContext(ctx: TCGLContextObj): cint32; cdecl; external;
function CGLFlushDrawable(ctx: TCGLContextObj): cint32; cdecl; external;
function CGLSetParameter(ctx: TCGLContextObj; pname: cint32; const params: pcint32): cint32; cdecl; external;
function pthread_main_np: cint; cdecl; external 'c';

var
  GScreens: array of TMacScreenSurface;
  GDesktopWindow: NSWindow = nil;
  GGLView: NSOpenGLView = nil;
  GGLContext: NSOpenGLContext = nil;
  GCGLContext: TCGLContextObj = nil;
  GOpenGLLib: TLibHandle = NilHandle;
  GSurfW: Integer = 1920;
  GSurfH: Integer = 1080;
  GNeedsRedraw: LongInt = 0;
  GClosedRequested: Boolean = False;
  GLastError: string = '';
  GModeInfo: string = '';

function GetMacWallpaperLastError: string;
begin
  Result := GLastError;
end;

function GetMacWallpaperModeInfo: string;
begin
  Result := GModeInfo;
end;

function ConsumeMacRedrawFlag: Boolean;
begin
  Result := InterLockedExchange(GNeedsRedraw, 0) <> 0;
end;

procedure ComputeDesktopFrame(out FrameRect: NSRect; out BackingW, BackingH: Integer);
var
  Screens: NSArray;
  Scr: NSScreen;
  R: NSRect;
  MinX, MinY, MaxX, MaxY, Scale, S: Double;
  I: NSUInteger;
begin
  MinX := 0;
  MinY := 0;
  MaxX := 1920;
  MaxY := 1080;
  Scale := 1.0;

  Screens := NSScreen.screens;
  if Assigned(Screens) and (Screens.count > 0) then
  begin
    for I := 0 to Screens.count - 1 do
    begin
      Scr := NSScreen(Screens.objectAtIndex(I));
      R := Scr.frame;
      if I = 0 then
      begin
        MinX := R.origin.x;
        MinY := R.origin.y;
        MaxX := R.origin.x + R.size.width;
        MaxY := R.origin.y + R.size.height;
      end
      else
      begin
        if R.origin.x < MinX then MinX := R.origin.x;
        if R.origin.y < MinY then MinY := R.origin.y;
        if (R.origin.x + R.size.width) > MaxX then MaxX := R.origin.x + R.size.width;
        if (R.origin.y + R.size.height) > MaxY then MaxY := R.origin.y + R.size.height;
      end;
      S := Scr.backingScaleFactor;
      if S > Scale then
        Scale := S;
    end;
  end
  else if Assigned(NSScreen.mainScreen) then
  begin
    R := NSScreen.mainScreen.frame;
    MinX := R.origin.x;
    MinY := R.origin.y;
    MaxX := R.origin.x + R.size.width;
    MaxY := R.origin.y + R.size.height;
    Scale := Max(1.0, NSScreen.mainScreen.backingScaleFactor);
  end;

  FrameRect.origin.x := MinX;
  FrameRect.origin.y := MinY;
  FrameRect.size.width := Max(640.0, MaxX - MinX);
  FrameRect.size.height := Max(480.0, MaxY - MinY);

  BackingW := Max(640, Round(FrameRect.size.width * Scale));
  BackingH := Max(480, Round(FrameRect.size.height * Scale));
end;

procedure ResolveRequiredGL33Procs;
  function ResolveGLSym(const AName: PChar): Pointer;
  begin
    Result := nil;
    if GOpenGLLib <> NilHandle then
      Result := GetProcedureAddress(GOpenGLLib, AName);
  end;
begin
  if GOpenGLLib = NilHandle then
    GOpenGLLib := LoadLibrary('/System/Library/Frameworks/OpenGL.framework/OpenGL');

  Pointer(glCreateShader) := ResolveGLSym('glCreateShader');
  Pointer(glShaderSource) := ResolveGLSym('glShaderSource');
  Pointer(glCompileShader) := ResolveGLSym('glCompileShader');
  Pointer(glGetShaderiv) := ResolveGLSym('glGetShaderiv');
  Pointer(glDeleteShader) := ResolveGLSym('glDeleteShader');
  Pointer(glCreateProgram) := ResolveGLSym('glCreateProgram');
  Pointer(glAttachShader) := ResolveGLSym('glAttachShader');
  Pointer(glLinkProgram) := ResolveGLSym('glLinkProgram');
  Pointer(glDeleteProgram) := ResolveGLSym('glDeleteProgram');
  Pointer(glUseProgram) := ResolveGLSym('glUseProgram');
  Pointer(glGetUniformLocation) := ResolveGLSym('glGetUniformLocation');
  Pointer(glUniform1i) := ResolveGLSym('glUniform1i');
  Pointer(glUniform1f) := ResolveGLSym('glUniform1f');
  Pointer(glUniform2f) := ResolveGLSym('glUniform2f');
  Pointer(glActiveTexture) := ResolveGLSym('glActiveTexture');
  Pointer(glGenVertexArrays) := ResolveGLSym('glGenVertexArrays');
  Pointer(glBindVertexArray) := ResolveGLSym('glBindVertexArray');
  Pointer(glDeleteVertexArrays) := ResolveGLSym('glDeleteVertexArrays');
  Pointer(glGenBuffers) := ResolveGLSym('glGenBuffers');
  Pointer(glBindBuffer) := ResolveGLSym('glBindBuffer');
  Pointer(glBufferData) := ResolveGLSym('glBufferData');
  Pointer(glDeleteBuffers) := ResolveGLSym('glDeleteBuffers');
  Pointer(glEnableVertexAttribArray) := ResolveGLSym('glEnableVertexAttribArray');
  Pointer(glVertexAttribPointer) := ResolveGLSym('glVertexAttribPointer');
end;

procedure CreateDesktopWindowAndContextOnMain;
const
  Attrs41: array[0..10] of UInt32 = (
    NSOpenGLPFAOpenGLProfile, NSOpenGLProfileVersion4_1Core,
    NSOpenGLPFADoubleBuffer,
    NSOpenGLPFAAccelerated,
    NSOpenGLPFAColorSize, 24,
    NSOpenGLPFAAlphaSize, 8,
    0, 0, 0
  );
  Attrs32: array[0..10] of UInt32 = (
    NSOpenGLPFAOpenGLProfile, NSOpenGLProfileVersion3_2Core,
    NSOpenGLPFADoubleBuffer,
    NSOpenGLPFAAccelerated,
    NSOpenGLPFAColorSize, 24,
    NSOpenGLPFAAlphaSize, 8,
    0, 0, 0
  );
var
  Screens: NSArray;
  Scr: NSScreen;
  FrameRect, ViewRect, BackingRect: NSRect;
  PixFmt: NSOpenGLPixelFormat;
  SharedCtx: NSOpenGLContext;
  SwapZero: cint32;
  Behav: NSWindowCollectionBehavior;
  I, Count: Integer;
begin
  if (Length(GScreens) > 0) and (GCGLContext <> nil) then
    Exit;

  NSApplication.sharedApplication;

  PixFmt := NSOpenGLPixelFormat.alloc.initWithAttributes(@Attrs41[0]);
  if PixFmt = nil then
    PixFmt := NSOpenGLPixelFormat.alloc.initWithAttributes(@Attrs32[0]);
  if PixFmt = nil then
  begin
    GLastError := 'NSOpenGLPixelFormat (OpenGL 3.2/4.1 Core Profile) creation failed';
    Exit;
  end;

  Behav := NSWindowCollectionBehaviorCanJoinAllSpaces or
           NSWindowCollectionBehaviorStationary or
           NSWindowCollectionBehaviorIgnoresCycle;

  Screens := NSScreen.screens;
  if Assigned(Screens) and (Screens.count > 0) then
    Count := Integer(Screens.count)
  else
    Count := 1;

  SetLength(GScreens, 0);
  for I := 0 to Count - 1 do
  begin
    if Assigned(Screens) and (I < Integer(Screens.count)) then
    begin
      Scr := NSScreen(Screens.objectAtIndex(I));
      FrameRect := Scr.frame;
    end
    else
      ComputeDesktopFrame(FrameRect, GSurfW, GSurfH);

    GDesktopWindow := NSWindow.alloc.initWithContentRect_styleMask_backing_defer(
      FrameRect,
      NSBorderlessWindowMask,
      NSBackingStoreBuffered,
      False
    );
    if GDesktopWindow = nil then Continue;

    GDesktopWindow.setReleasedWhenClosed(False);
    GDesktopWindow.setLevel(CGWindowLevelForKey(kCGDesktopWindowLevelKey));
    GDesktopWindow.setCollectionBehavior(Behav);
    GDesktopWindow.setIgnoresMouseEvents(True);
    GDesktopWindow.setOpaque(True);
    GDesktopWindow.setHasShadow(False);
    GDesktopWindow.setExcludedFromWindowsMenu(True);
    GDesktopWindow.setAcceptsMouseMovedEvents(False);
    GDesktopWindow.setFrame_display(FrameRect, True);

    ViewRect.origin.x := 0;
    ViewRect.origin.y := 0;
    ViewRect.size := FrameRect.size;

    GGLView := NSOpenGLView.alloc.initWithFrame_pixelFormat(ViewRect, PixFmt);
    if GGLView = nil then
    begin
      GDesktopWindow.close;
      GDesktopWindow.release;
      Continue;
    end;

    if Length(GScreens) > 0 then
    begin
      SharedCtx := NSOpenGLContext.alloc.initWithFormat_shareContext(PixFmt, GScreens[0].GLContext);
      if SharedCtx <> nil then
      begin
        GGLView.setOpenGLContext(SharedCtx);
        SharedCtx.setView(GGLView);
        SharedCtx.release;
      end;
    end;

    GGLView.setWantsBestResolutionOpenGLSurface(True);
    GDesktopWindow.setContentView(GGLView);
    GDesktopWindow.orderFrontRegardless;

    GGLContext := GGLView.openGLContext;
    if GGLContext = nil then Continue;

    GGLContext.update;
    GCGLContext := GGLContext.CGLContextObj;
    if GCGLContext <> nil then
    begin
      SwapZero := 0;
      CGLSetParameter(GCGLContext, kCGLCPSwapInterval, @SwapZero);
    end;

    SetLength(GScreens, Length(GScreens) + 1);
    with GScreens[High(GScreens)] do
    begin
      Window := GDesktopWindow;
      GLView := GGLView;
      GLContext := GGLContext;
      CGLContext := GCGLContext;
      SurfW := Max(640, Round(FrameRect.size.width));
      SurfH := Max(480, Round(FrameRect.size.height));
      BackingRect := GGLView.convertRectToBacking(GGLView.bounds);
      if (BackingRect.size.width > 0) and (BackingRect.size.height > 0) then
      begin
        SurfW := Max(640, Round(BackingRect.size.width));
        SurfH := Max(480, Round(BackingRect.size.height));
      end;
      VAO := 0;
      VBO := 0;
    end;
  end;

  PixFmt.release;

  if Length(GScreens) = 0 then
  begin
    GLastError := 'Failed to create any macOS desktop NSOpenGLView surface';
    Exit;
  end;

  GDesktopWindow := GScreens[0].Window;
  GGLView := GScreens[0].GLView;
  GGLContext := GScreens[0].GLContext;
  GCGLContext := GScreens[0].CGLContext;
  GSurfW := GScreens[0].SurfW;
  GSurfH := GScreens[0].SurfH;

  CGLSetCurrentContext(nil);
end;

procedure PrepareMacDesktopWindowOnMainThread;
begin
  if pthread_main_np() <> 0 then
    CreateDesktopWindowAndContextOnMain;
end;

function InitMacDesktopSurface(out AWidth, AHeight: Integer): Boolean;
var
  RendererPtr, VersionPtr: PAnsiChar;
  RendererStr, VersionStr: string;
begin
  Result := False;
  GLastError := '';
  GModeInfo := '';
  GClosedRequested := False;

  if (GDesktopWindow = nil) or (GCGLContext = nil) then
  begin
    if pthread_main_np() <> 0 then
      CreateDesktopWindowAndContextOnMain
    else
    begin
      GLastError := 'macOS NSWindow must be prepared on main thread before starting render thread';
      Exit;
    end;
  end;

  if GCGLContext = nil then
  begin
    if GLastError = '' then
      GLastError := 'CGLContextObj is nil';
    Exit;
  end;

  if CGLSetCurrentContext(GCGLContext) <> 0 then
  begin
    GLastError := 'CGLSetCurrentContext failed on background render thread';
    Exit;
  end;

  ResolveRequiredGL33Procs;
  if (Pointer(glCreateShader) = nil) or (Pointer(glCreateProgram) = nil) or
     (Pointer(glGenVertexArrays) = nil) or (Pointer(glGenBuffers) = nil) or
     (Pointer(glActiveTexture) = nil) then
  begin
    GLastError := 'Failed to resolve OpenGL 3.2/4.1 Core symbols from OpenGL.framework';
    CGLSetCurrentContext(nil);
    Exit;
  end;

  AWidth := GSurfW;
  AHeight := GSurfH;

  RendererStr := 'Apple OpenGL Core';
  RendererPtr := PAnsiChar(glGetString(GL_RENDERER));
  if RendererPtr <> nil then
    RendererStr := Trim(string(RendererPtr));

  VersionStr := '';
  VersionPtr := PAnsiChar(glGetString(GL_VERSION));
  if VersionPtr <> nil then
    VersionStr := Trim(string(VersionPtr));

  if VersionStr <> '' then
    GModeInfo := Format('Cocoa kCGDesktopWindowLevel (%d screens) | %s (%s)',
      [Length(GScreens), RendererStr, VersionStr])
  else
    GModeInfo := Format('Cocoa kCGDesktopWindowLevel (%d screens) | %s',
      [Length(GScreens), RendererStr]);

  glViewport(0, 0, AWidth, AHeight);
  Result := True;
end;

function GetMacSurfaceSize(out AWidth, AHeight: Integer): Boolean;
begin
  AWidth := GSurfW;
  AHeight := GSurfH;
  Result := (GCGLContext <> nil) and (AWidth > 0) and (AHeight > 0);
end;

procedure SwapMacGLBuffers;
const
  Quad: array[0..7] of Single = (-1, -1,  1, -1,  -1, 1,  1, 1);
var
  CurProg, TexA, TexB, LocRes: GLint;
  I: Integer;
begin
  if GCGLContext = nil then Exit;

  if Length(GScreens) <= 1 then
  begin
    CGLFlushDrawable(GCGLContext);
    Exit;
  end;

  CurProg := 0;
  TexA := 0;
  TexB := 0;
  glGetIntegerv(GL_CURRENT_PROGRAM, @CurProg);
  glActiveTexture(GL_TEXTURE0);
  glGetIntegerv(GL_TEXTURE_BINDING_2D, @TexA);
  glActiveTexture(GL_TEXTURE1);
  glGetIntegerv(GL_TEXTURE_BINDING_2D, @TexB);

  CGLFlushDrawable(GCGLContext);

  if (CurProg > 0) and (TexA > 0) then
  begin
    for I := 1 to High(GScreens) do
    begin
      if GScreens[I].CGLContext = nil then Continue;
      if CGLSetCurrentContext(GScreens[I].CGLContext) <> 0 then Continue;

      if GScreens[I].VAO = 0 then
      begin
        glGenVertexArrays(1, @GScreens[I].VAO);
        glGenBuffers(1, @GScreens[I].VBO);
        glBindVertexArray(GScreens[I].VAO);
        glBindBuffer(GL_ARRAY_BUFFER, GScreens[I].VBO);
        glBufferData(GL_ARRAY_BUFFER, SizeOf(Quad), @Quad[0], GL_STATIC_DRAW);
        glEnableVertexAttribArray(0);
        glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 2 * SizeOf(Single), nil);
      end;

      glViewport(0, 0, GScreens[I].SurfW, GScreens[I].SurfH);
      glUseProgram(GLuint(CurProg));
      LocRes := glGetUniformLocation(GLuint(CurProg), 'u_res');
      if LocRes >= 0 then
        glUniform2f(LocRes, GScreens[I].SurfW, GScreens[I].SurfH);

      glActiveTexture(GL_TEXTURE0);
      glBindTexture(GL_TEXTURE_2D, GLuint(TexA));
      glActiveTexture(GL_TEXTURE1);
      glBindTexture(GL_TEXTURE_2D, GLuint(TexB));

      glBindVertexArray(GScreens[I].VAO);
      glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
      CGLFlushDrawable(GScreens[I].CGLContext);
    end;

    CGLSetCurrentContext(GCGLContext);
    glViewport(0, 0, GSurfW, GSurfH);
    glUseProgram(GLuint(CurProg));
    LocRes := glGetUniformLocation(GLuint(CurProg), 'u_res');
    if LocRes >= 0 then
      glUniform2f(LocRes, GSurfW, GSurfH);
  end;
end;

function PlatformPollEvents: Boolean;
begin
  Result := (GCGLContext <> nil) and (not GClosedRequested);
end;

procedure ShutdownMacDesktopSurface;
var
  I: Integer;
begin
  if pthread_main_np() = 0 then
  begin
    // Render thread teardown: release per-context OpenGL objects and unbind CGL
    for I := 0 to High(GScreens) do
      if GScreens[I].CGLContext <> nil then
      begin
        if CGLSetCurrentContext(GScreens[I].CGLContext) = 0 then
        begin
          if GScreens[I].VBO <> 0 then glDeleteBuffers(1, @GScreens[I].VBO);
          if GScreens[I].VAO <> 0 then glDeleteVertexArrays(1, @GScreens[I].VAO);
          GScreens[I].VBO := 0;
          GScreens[I].VAO := 0;
        end;
      end;
    CGLSetCurrentContext(nil);
  end
  else
  begin
    // Main thread teardown (after render thread has exited): close NSWindows & Views
    CGLSetCurrentContext(nil);
    for I := 0 to High(GScreens) do
    begin
      if GScreens[I].Window <> nil then
      begin
        GScreens[I].Window.orderOut(nil);
        GScreens[I].Window.close;
        GScreens[I].Window.release;
      end;
      if GScreens[I].GLView <> nil then
        GScreens[I].GLView.release;
    end;
    SetLength(GScreens, 0);
    GDesktopWindow := nil;
    GGLView := nil;
    GGLContext := nil;
    GCGLContext := nil;
  end;
end;
{$ENDIF}

end.
