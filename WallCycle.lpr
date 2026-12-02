program WallCycle;

{$mode objfpc}{$H+}

uses
  {$IFDEF UNIX}
  cthreads,
  clocale,
  {$ENDIF}
  Interfaces, // LCL widgetset (GTK2/Qt5/Qt6 on Linux, Win32 on Windows)
  Forms,
  uConfig,
  uLuminanceFilter,
  uPlaylistScanner,
  uImageOverlay,
  uWallpaperBackend,
  uWallHavenClient,
  uEmbeddedIcon,
  uShaderEngine,
  {$IFDEF WINDOWS}
  uWinWallpaper,
  uWinScreensaver,
  {$ENDIF}
  {$IFDEF LINUX}
  uWaylandLayer,
  {$ENDIF}
  {$IFDEF DARWIN}
  uMacWallpaper,
  {$ENDIF}
  uLiveWallpaper,
  uMainForm;

{$R *.res}
{$IFDEF WINDOWS}
{$R WallCycleIcon.res}
{$ENDIF}

begin
  RequireDerivedFormResource := True;
  Application.Scaled:=True;
  Application.Initialize;
  {$IFDEF WINDOWS}
  if TryRunWindowsScreensaver then
    Exit;
  {$ENDIF}
  Application.CreateForm(TMainForm, MainForm);
  Application.Run;
end.
