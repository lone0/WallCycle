unit uConfig;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Contnrs, fpjson, jsonparser;

type
  TOverlayCorner = (ocTopLeft, ocTopRight, ocBottomLeft, ocBottomRight);

  TWallpaperTransition = (
    wtNone,
    wtFade,
    wtWipe,
    wtLeft,
    wtRight,
    wtCenter,
    wtFilmBurn,
    wtNaturalWave,
    wtRainMelt,
    wtInkDissolve,
    wtPrismWipe,
    wtEarthquakeCollapse,
    wtPuzzleBuild,
    wtKaleidoPrism,
    wtBioluminescentSpores,
    wtShatteredGlass
  );

  TMultiMonitorMode = (
    mmPrimary,
    mmIndependent,
    mmSpan
  );

  TLinuxBackendMode = (
    lbAuto,
    lbGnome,
    lbCinnamon,
    lbMate,
    lbKDE,
    lbXFCE,
    lbHyprland,
    lbSway,
    lbNiri,
    lbUmbriel,
    lbAwww,
    lbSwww,
    lbFeh,
    lbNitrogen,
    lbOpenGLLayer
  );

  TSourceKind = (skLocalFolder, skWallHaven);

  TWallpaperSource = class
  public
    Enabled: Boolean;
    Kind: TSourceKind;
    Target: string;     // Path for skLocalFolder, Query string for skWallHaven
    Sorting: string;    // 'random', 'toplist', 'favorites', 'views'
    Categories: string; // '100', '110', '111'
    Purity: string;     // '100'
    constructor Create(AEnabled: Boolean; AKind: TSourceKind; const ATarget: string;
      const ASorting: string = 'toplist'; const ACategories: string = '100';
      const APurity: string = '100');
    function DisplayLabel: string;
    function GetWallHavenSubDir(const BaseCacheDir: string): string;
  end;

  TWallCycleConfig = class
  public
    IntervalMinutes: Integer;
    ScreensaverIntervalSeconds: Integer;
    IncludeSubfolders: Boolean;
    ShuffleOrder: Boolean;
    TransitionStyle: TWallpaperTransition;
    EnabledTransitions: TStringList;
    RandomTransition: Boolean;
    TransitionDurationMs: Integer;
    MultiMonitorMode: TMultiMonitorMode;
    Sources: TObjectList; // Owns TWallpaperSource items

    // Date & Time overlay preferences
    OverlayEnabled: Boolean;
    OverlayCorner: TOverlayCorner;
    OverlayDateFormat: string;
    OverlayTimeFormat: string;
    OverlayShowSeconds: Boolean;
    OverlayTimeFontName: string;
    OverlayTimeFontSize: Integer;
    OverlayDateFontName: string;
    OverlayDateFontSize: Integer;
    OverlayBackdropOpacity: Byte; // 0..255
    OverlayTransparentBg: Boolean;
    OverlayMarginX: Integer;
    OverlayMarginY: Integer;

    // Global Luminance / darkness filter (applies to BOTH local PC folders & WallHaven)
    DarkFilterEnabled: Boolean;
    MaxLuminance: Double;         // 0.0..1.0 (ITU-R BT.709)
    CheckIconZone: Boolean;
    IconZoneMaxLuminance: Double; // Stricter threshold for left 24% icon column

    // WallHaven.cc API global credentials, filters & cache
    WallHavenApiKey: string;
    WallHavenAtLeast: string;        // 'auto', '', or '1920x1080', etc.
    WallHavenRatio: string;          // '', '16x9', '16x10', '21x9', '9x16', 'landscape', 'portrait'
    WallHavenCategories: string;     // '100'..'111' (General, Anime, People)
    WallHavenPurity: string;         // '100'..'111' (SFW, Sketchy, NSFW)
    WallHavenMaxPages: Integer;      // Depth in pages (default 10)
    WallHavenCacheDir: string;
    WallHavenMaxCached: Integer;
    DailySourceRecheck: Boolean;
    LastDailyRecheckUtc: Int64;

    // Favorites & permanent Blacklist
    FavoritesDir: string;
    BlacklistedItems: TStringList;   // Contains full paths and/or 'wh:<id>' tokens

    // Smart Pause & OS / OpenGL Backend preferences
    SmartPauseFullscreen: Boolean;
    SmartPauseOnBattery: Boolean;
    LinuxBackend: TLinuxBackendMode;
    UseOpenGLEngine: Boolean;
    StartMinimized: Boolean;
    AutoStart: Boolean;

    constructor Create;
    destructor Destroy; override;
    function GetConfigFilePath: string;
    function GetDefaultCacheDir: string;
    function GetDefaultFavoritesDir: string;
    function GetSource(Index: Integer): TWallpaperSource;
    procedure AddLocalFolder(const DirPath: string; AEnabled: Boolean = True);
    procedure AddWallHavenSource(const Query, Sorting, Categories, Purity: string;
      AEnabled: Boolean = True);
    function IsBlacklisted(const FilePath: string; const WhId: string = ''): Boolean;
    function AddToBlacklist(const FilePath: string; out DeletedFromCache: Boolean): Boolean;
    procedure ClearBlacklist;
    function SaveFavorite(const SourcePath: string; out DestPath, ErrMsg: string): Boolean;
    function ResolveNextTransition(var SeqIdx: Integer): TWallpaperTransition;
    procedure Load;
    procedure Save;
    procedure SaveScreensaverIntervalOnly(ASeconds: Integer);
  end;

function ExtractWallHavenIdFromPath(const FilePath: string; out WhId: string): Boolean;
function CornerToStr(C: TOverlayCorner): string;
function StrToCorner(const S: string): TOverlayCorner;
function TransitionToStr(T: TWallpaperTransition): string;
function StrToTransition(const S: string): TWallpaperTransition;
function TransitionLabel(T: TWallpaperTransition): string;
function MultiMonitorToStr(M: TMultiMonitorMode): string;
function StrToMultiMonitor(const S: string): TMultiMonitorMode;
function BackendToStr(B: TLinuxBackendMode): string;
function StrToBackend(const S: string): TLinuxBackendMode;
function SourceKindToStr(K: TSourceKind): string;
function StrToSourceKind(const S: string): TSourceKind;

implementation

function ExtractWallHavenIdFromPath(const FilePath: string; out WhId: string): Boolean;
var
  BaseName, Tail, Cand: string;
  P, I: Integer;
  Ch: Char;
begin
  Result := False;
  WhId := '';
  if Trim(FilePath) = '' then Exit;

  BaseName := LowerCase(ChangeFileExt(ExtractFileName(FilePath), ''));
  P := Pos('wallhaven-', BaseName);
  if P = 0 then
    P := Pos('wallhaven_', BaseName);
  if P = 0 then Exit;

  Tail := Copy(BaseName, P + 10, Length(BaseName));
  Cand := '';
  for I := 1 to Length(Tail) do
  begin
    Ch := Tail[I];
    if Ch in ['a'..'z', '0'..'9'] then
      Cand := Cand + Ch
    else
      Break;
  end;

  if (Length(Cand) >= 5) and (Length(Cand) <= 7) then
  begin
    WhId := Cand;
    Result := True;
  end;
end;

function CornerToStr(C: TOverlayCorner): string;
begin
  case C of
    ocTopLeft: Result := 'top-left';
    ocTopRight: Result := 'top-right';
    ocBottomLeft: Result := 'bottom-left';
    ocBottomRight: Result := 'bottom-right';
  else
    Result := 'top-right';
  end;
end;

function StrToCorner(const S: string): TOverlayCorner;
begin
  if S = 'top-left' then Exit(ocTopLeft);
  if S = 'bottom-left' then Exit(ocBottomLeft);
  if S = 'bottom-right' then Exit(ocBottomRight);
  Result := ocTopRight;
end;

function TransitionToStr(T: TWallpaperTransition): string;
begin
  case T of
    wtNone: Result := 'none';
    wtFade: Result := 'fade';
    wtWipe: Result := 'wipe';
    wtLeft: Result := 'left';
    wtRight: Result := 'right';
    wtCenter: Result := 'center';
    wtFilmBurn: Result := 'film_burn';
    wtNaturalWave: Result := 'natural_wave';
    wtRainMelt: Result := 'rain_melt';
    wtInkDissolve: Result := 'ink_dissolve';
    wtPrismWipe: Result := 'prism_wipe';
    wtEarthquakeCollapse: Result := 'earthquake_collapse';
    wtPuzzleBuild: Result := 'puzzle_build';
    wtKaleidoPrism: Result := 'kaleido_prism';
    wtBioluminescentSpores: Result := 'bioluminescent_spores';
    wtShatteredGlass: Result := 'shattered_glass';
  else
    Result := 'fade';
  end;
end;

function StrToTransition(const S: string): TWallpaperTransition;
var
  LowS: string;
begin
  LowS := LowerCase(Trim(S));
  if LowS = 'none' then Exit(wtNone);
  if LowS = 'wipe' then Exit(wtWipe);
  if LowS = 'left' then Exit(wtLeft);
  if LowS = 'right' then Exit(wtRight);
  if LowS = 'center' then Exit(wtCenter);
  if LowS = 'film_burn' then Exit(wtFilmBurn);
  if LowS = 'natural_wave' then Exit(wtNaturalWave);
  if LowS = 'rain_melt' then Exit(wtRainMelt);
  if LowS = 'ink_dissolve' then Exit(wtInkDissolve);
  if LowS = 'prism_wipe' then Exit(wtPrismWipe);
  if LowS = 'earthquake_collapse' then Exit(wtEarthquakeCollapse);
  if LowS = 'puzzle_build' then Exit(wtPuzzleBuild);
  if LowS = 'kaleido_prism' then Exit(wtKaleidoPrism);
  if LowS = 'bioluminescent_spores' then Exit(wtBioluminescentSpores);
  if LowS = 'shattered_glass' then Exit(wtShatteredGlass);
  Result := wtFade;
end;

function TransitionLabel(T: TWallpaperTransition): string;
begin
  case T of
    wtNone: Result := 'None (instant)';
    wtFade: Result := 'Crossfade (Fade)';
    wtWipe: Result := 'Wipe';
    wtLeft: Result := 'Slide Left';
    wtRight: Result := 'Slide Right';
    wtCenter: Result := 'Expand from Center';
    wtFilmBurn: Result := 'Film Burn (GLSL)';
    wtNaturalWave: Result := 'Natural Wave (GLSL)';
    wtRainMelt: Result := 'Rain Melt (GLSL)';
    wtInkDissolve: Result := 'Ink Dissolve (GLSL)';
    wtPrismWipe: Result := 'Prism Wipe (GLSL)';
    wtEarthquakeCollapse: Result := 'Earthquake Collapse (GLSL)';
    wtPuzzleBuild: Result := 'Puzzle Build (GLSL)';
    wtKaleidoPrism: Result := 'Kaleido Prism (GLSL)';
    wtBioluminescentSpores: Result := 'Bioluminescent Spores (GLSL)';
    wtShatteredGlass: Result := 'Shattered Glass (GLSL)';
  else
    Result := 'Crossfade (Fade)';
  end;
end;

function MultiMonitorToStr(M: TMultiMonitorMode): string;
begin
  case M of
    mmPrimary: Result := 'primary';
    mmIndependent: Result := 'independent';
    mmSpan: Result := 'span';
  else
    Result := 'primary';
  end;
end;

function StrToMultiMonitor(const S: string): TMultiMonitorMode;
var
  LowS: string;
begin
  LowS := LowerCase(Trim(S));
  if LowS = 'independent' then Exit(mmIndependent);
  if LowS = 'span' then Exit(mmSpan);
  Result := mmPrimary;
end;

function BackendToStr(B: TLinuxBackendMode): string;
begin
  case B of
    lbAuto: Result := 'auto';
    lbGnome: Result := 'gnome';
    lbCinnamon: Result := 'cinnamon';
    lbMate: Result := 'mate';
    lbKDE: Result := 'kde';
    lbXFCE: Result := 'xfce';
    lbHyprland: Result := 'hyprland';
    lbSway: Result := 'sway';
    lbNiri: Result := 'niri';
    lbUmbriel: Result := 'umbriel';
    lbAwww: Result := 'awww';
    lbSwww: Result := 'swww';
    lbFeh: Result := 'feh';
    lbNitrogen: Result := 'nitrogen';
    lbOpenGLLayer: Result := 'opengl_layer';
  else
    Result := 'auto';
  end;
end;

function StrToBackend(const S: string): TLinuxBackendMode;
begin
  if S = 'gnome' then Exit(lbGnome);
  if S = 'cinnamon' then Exit(lbCinnamon);
  if S = 'mate' then Exit(lbMate);
  if S = 'kde' then Exit(lbKDE);
  if S = 'xfce' then Exit(lbXFCE);
  if S = 'hyprland' then Exit(lbHyprland);
  if S = 'sway' then Exit(lbSway);
  if S = 'niri' then Exit(lbNiri);
  if S = 'umbriel' then Exit(lbUmbriel);
  if S = 'awww' then Exit(lbAwww);
  if S = 'swww' then Exit(lbSwww);
  if S = 'feh' then Exit(lbFeh);
  if S = 'nitrogen' then Exit(lbNitrogen);
  if S = 'opengl_layer' then Exit(lbOpenGLLayer);
  Result := lbAuto;
end;

function SourceKindToStr(K: TSourceKind): string;
begin
  if K = skWallHaven then
    Result := 'wallhaven'
  else
    Result := 'local';
end;

function StrToSourceKind(const S: string): TSourceKind;
begin
  if LowerCase(S) = 'wallhaven' then
    Result := skWallHaven
  else
    Result := skLocalFolder;
end;

{ TWallpaperSource }

constructor TWallpaperSource.Create(AEnabled: Boolean; AKind: TSourceKind;
  const ATarget: string; const ASorting: string; const ACategories: string;
  const APurity: string);
begin
  inherited Create;
  Enabled := AEnabled;
  Kind := AKind;
  Target := ATarget;
  Sorting := ASorting;
  Categories := ACategories;
  Purity := APurity;
end;

function TWallpaperSource.DisplayLabel: string;
begin
  if Kind = skWallHaven then
    Result := Format('[WallHaven.cc] "%s" (%s · Cat:%s · Pur:%s)',
      [Target, Sorting, Categories, Purity])
  else
    Result := '[PC Folder] ' + Target;
end;

function EncodePathSlug(const Raw: string): string;
var
  I: Integer;
  Ch: Char;
  HashVal: Cardinal;
begin
  Result := '';
  HashVal := 2166136261;
  for I := 1 to Length(Raw) do
  begin
    Ch := Raw[I];
    HashVal := (HashVal xor Ord(Ch)) * 16777619;
    if Ch in ['A'..'Z'] then
      Result := Result + Chr(Ord(Ch) + 32)
    else if Ch in ['a'..'z', '0'..'9', '-'] then
      Result := Result + Ch
    else if Ch = ' ' then
      Result := Result + '_'
    else
      Result := Result + '_' + LowerCase(IntToHex(Ord(Ch), 2));
  end;

  while (Length(Result) > 0) and (Result[1] = '_') do
    Delete(Result, 1, 1);
  while (Length(Result) > 0) and (Result[Length(Result)] = '_') do
    Delete(Result, Length(Result), 1);

  if Result = '' then
    Result := 'default';

  if Length(Result) > 64 then
    Result := Copy(Result, 1, 55) + '_' + LowerCase(IntToHex(HashVal, 8));
end;

function TWallpaperSource.GetWallHavenSubDir(const BaseCacheDir: string): string;
var
  Slug, SortSlug: string;
begin
  Slug := EncodePathSlug(Target);
  SortSlug := EncodePathSlug(Sorting);
  Result := IncludeTrailingPathDelimiter(BaseCacheDir) + Slug + '_' + SortSlug;
end;

{ TWallCycleConfig }

constructor TWallCycleConfig.Create;
begin
  inherited Create;
  Sources := TObjectList.Create(True);
  EnabledTransitions := TStringList.Create;
  EnabledTransitions.Duplicates := dupIgnore;
  EnabledTransitions.CaseSensitive := False;
  BlacklistedItems := TStringList.Create;
  BlacklistedItems.Duplicates := dupIgnore;
  BlacklistedItems.CaseSensitive := False;

  IntervalMinutes := 15;
  ScreensaverIntervalSeconds := 15;
  IncludeSubfolders := True;
  ShuffleOrder := True;
  TransitionStyle := wtRainMelt;
  EnabledTransitions.Add(TransitionToStr(wtRainMelt));
  RandomTransition := False;
  TransitionDurationMs := 1800;
  MultiMonitorMode := mmPrimary;

  OverlayEnabled := True;
  OverlayCorner := ocTopRight;
  OverlayDateFormat := 'ddd dd mmm yyyy';
  OverlayTimeFormat := 'hh:nn';
  OverlayShowSeconds := False;
  OverlayTimeFontName := 'Sans';
  OverlayTimeFontSize := 32;
  OverlayDateFontName := 'Sans';
  OverlayDateFontSize := 14;
  OverlayBackdropOpacity := 175;
  OverlayTransparentBg := False;
  OverlayMarginX := 40;
  OverlayMarginY := 40;

  DarkFilterEnabled := True;
  MaxLuminance := 0.38;
  CheckIconZone := True;
  IconZoneMaxLuminance := 0.32;

  WallHavenApiKey := '';
  WallHavenAtLeast := 'auto';
  WallHavenRatio := '';
  WallHavenCategories := '100';
  WallHavenPurity := '100';
  WallHavenMaxPages := 10;
  WallHavenCacheDir := GetDefaultCacheDir;
  WallHavenMaxCached := 100;
  DailySourceRecheck := True;
  LastDailyRecheckUtc := 0;

  FavoritesDir := GetDefaultFavoritesDir;

  SmartPauseFullscreen := True;
  SmartPauseOnBattery := True;
  LinuxBackend := lbAuto;
  UseOpenGLEngine := True;
  StartMinimized := False;
  AutoStart := False;

  // Default WallHaven source
  AddWallHavenSource('dark landscape', 'toplist', '100', '100', False);
end;

destructor TWallCycleConfig.Destroy;
begin
  BlacklistedItems.Free;
  EnabledTransitions.Free;
  Sources.Free;
  inherited Destroy;
end;

function TWallCycleConfig.GetConfigFilePath: string;
var
  Dir: string;
begin
  Dir := IncludeTrailingPathDelimiter(GetAppConfigDir(False));
  ForceDirectories(Dir);
  Result := Dir + 'wallcycle.json';
end;

function TWallCycleConfig.GetDefaultCacheDir: string;
begin
  Result := IncludeTrailingPathDelimiter(GetAppConfigDir(False)) + 'wallhaven_cache';
end;

function TWallCycleConfig.GetDefaultFavoritesDir: string;
begin
  Result := IncludeTrailingPathDelimiter(GetAppConfigDir(False)) + 'favorites';
end;

function TWallCycleConfig.GetSource(Index: Integer): TWallpaperSource;
begin
  Result := TWallpaperSource(Sources[Index]);
end;

procedure TWallCycleConfig.AddLocalFolder(const DirPath: string; AEnabled: Boolean);
var
  I: Integer;
  Src: TWallpaperSource;
begin
  for I := 0 to Sources.Count - 1 do
  begin
    Src := GetSource(I);
    if (Src.Kind = skLocalFolder) and (Src.Target = DirPath) then
    begin
      if AEnabled then Src.Enabled := True;
      Exit;
    end;
  end;
  Sources.Add(TWallpaperSource.Create(AEnabled, skLocalFolder, DirPath));
end;

procedure TWallCycleConfig.AddWallHavenSource(const Query, Sorting, Categories,
  Purity: string; AEnabled: Boolean);
var
  I: Integer;
  Src: TWallpaperSource;
  Q: string;
begin
  Q := Trim(Query);
  if Q = '' then Exit;
  for I := 0 to Sources.Count - 1 do
  begin
    Src := GetSource(I);
    if (Src.Kind = skWallHaven) and (SameText(Src.Target, Q)) and
       (SameText(Src.Sorting, Sorting)) then
    begin
      Src.Categories := Categories;
      Src.Purity := Purity;
      if AEnabled then Src.Enabled := True;
      Exit;
    end;
  end;
  Sources.Add(TWallpaperSource.Create(AEnabled, skWallHaven, Q, Sorting, Categories, Purity));
end;

function TWallCycleConfig.IsBlacklisted(const FilePath: string; const WhId: string): Boolean;
var
  I: Integer;
  ExtractedId, Token, Entry: string;
begin
  Result := False;
  Token := '';
  if Trim(WhId) <> '' then
    Token := 'wh:' + LowerCase(Trim(WhId))
  else if ExtractWallHavenIdFromPath(FilePath, ExtractedId) then
    Token := 'wh:' + LowerCase(ExtractedId);

  for I := 0 to BlacklistedItems.Count - 1 do
  begin
    Entry := Trim(BlacklistedItems[I]);
    if Entry = '' then Continue;
    if (Token <> '') and SameText(Entry, Token) then
      Exit(True);
    if (FilePath <> '') and SameFileName(Entry, FilePath) then
      Exit(True);
  end;
end;

function TWallCycleConfig.AddToBlacklist(const FilePath: string;
  out DeletedFromCache: Boolean): Boolean;
var
  WhId, Token, CachePrefix, NormPath: string;
begin
  Result := False;
  DeletedFromCache := False;
  if Trim(FilePath) = '' then Exit;

  if ExtractWallHavenIdFromPath(FilePath, WhId) then
  begin
    Token := 'wh:' + LowerCase(WhId);
    if BlacklistedItems.IndexOf(Token) < 0 then
      BlacklistedItems.Add(Token);
  end;

  if BlacklistedItems.IndexOf(FilePath) < 0 then
    BlacklistedItems.Add(FilePath);

  CachePrefix := LowerCase(IncludeTrailingPathDelimiter(ExpandFileName(WallHavenCacheDir)));
  NormPath := LowerCase(ExpandFileName(FilePath));
  if (Pos(CachePrefix, NormPath) = 1) and FileExists(FilePath) then
    DeletedFromCache := DeleteFile(FilePath);

  Result := True;
end;

procedure TWallCycleConfig.ClearBlacklist;
begin
  BlacklistedItems.Clear;
end;

function TWallCycleConfig.SaveFavorite(const SourcePath: string;
  out DestPath, ErrMsg: string): Boolean;
var
  BaseName, Ext, NameNoExt: string;
  SrcFS, DstFS: TFileStream;
  Suffix: Integer;
begin
  Result := False;
  DestPath := '';
  ErrMsg := '';
  if (Trim(SourcePath) = '') or (not FileExists(SourcePath)) then
  begin
    ErrMsg := 'Source image file not found.';
    Exit;
  end;

  if Trim(FavoritesDir) = '' then
    FavoritesDir := GetDefaultFavoritesDir;
  if not ForceDirectories(FavoritesDir) then
  begin
    ErrMsg := 'Unable to create favorites folder: ' + FavoritesDir;
    Exit;
  end;

  BaseName := ExtractFileName(SourcePath);
  DestPath := IncludeTrailingPathDelimiter(FavoritesDir) + BaseName;
  if SameFileName(SourcePath, DestPath) or FileExists(DestPath) then
  begin
    if FileExists(DestPath) then
    begin
      if SameFileName(SourcePath, DestPath) then
      begin
        Result := True;
        Exit;
      end;
      NameNoExt := ChangeFileExt(BaseName, '');
      Ext := ExtractFileExt(BaseName);
      if Pos('wallhaven-', LowerCase(NameNoExt)) = 1 then
      begin
        Result := True;
        Exit;
      end;
      Suffix := 2;
      while FileExists(IncludeTrailingPathDelimiter(FavoritesDir) +
        NameNoExt + '_' + IntToStr(Suffix) + Ext) do
        Inc(Suffix);
      DestPath := IncludeTrailingPathDelimiter(FavoritesDir) +
        NameNoExt + '_' + IntToStr(Suffix) + Ext;
    end;
  end;

  try
    SrcFS := TFileStream.Create(SourcePath, fmOpenRead or fmShareDenyNone);
    try
      DstFS := TFileStream.Create(DestPath, fmCreate);
      try
        DstFS.CopyFrom(SrcFS, 0);
      finally
        DstFS.Free;
      end;
    finally
      SrcFS.Free;
    end;
    Result := True;
  except
    on E: Exception do
    begin
      ErrMsg := E.Message;
      Result := False;
    end;
  end;
end;

function TWallCycleConfig.ResolveNextTransition(var SeqIdx: Integer): TWallpaperTransition;
var
  T: TWallpaperTransition;
  ActiveList: array of TWallpaperTransition;
  Count: Integer;
begin
  SetLength(ActiveList, 0);
  Count := 0;
  for T := wtFade to wtShatteredGlass do
  begin
    if EnabledTransitions.IndexOf(TransitionToStr(T)) >= 0 then
    begin
      SetLength(ActiveList, Count + 1);
      ActiveList[Count] := T;
      Inc(Count);
    end;
  end;

  if Count = 0 then
    Exit(wtNone);
  if Count = 1 then
    Exit(ActiveList[0]);

  if RandomTransition then
    Result := ActiveList[Random(Count)]
  else
  begin
    Result := ActiveList[SeqIdx mod Count];
    SeqIdx := (SeqIdx + 1) mod Count;
  end;
end;

procedure TWallCycleConfig.Load;
var
  Path, ItemStr, LegacyTrans: string;
  FS: TFileStream;
  Data: TJSONData;
  Obj, SrcObj: TJSONObject;
  Arr: TJSONArray;
  I, LegacySize, LegacyMargin: Integer;
  LegacyFont: string;
  T: TWallpaperTransition;
begin
  Path := GetConfigFilePath;
  if not FileExists(Path) then Exit;

  Data := nil;
  FS := TFileStream.Create(Path, fmOpenRead or fmShareDenyWrite);
  try
    Data := GetJSON(FS);
    if not (Data is TJSONObject) then Exit;
    Obj := TJSONObject(Data);

    IntervalMinutes := Obj.Get('intervalMinutes', IntervalMinutes);
    if IntervalMinutes < 1 then IntervalMinutes := 1;
    ScreensaverIntervalSeconds := Obj.Get('screensaverIntervalSeconds', ScreensaverIntervalSeconds);
    if ScreensaverIntervalSeconds < 3 then ScreensaverIntervalSeconds := 3;
    if ScreensaverIntervalSeconds > 3600 then ScreensaverIntervalSeconds := 3600;
    IncludeSubfolders := Obj.Get('includeSubfolders', IncludeSubfolders);
    ShuffleOrder := Obj.Get('shuffleOrder', ShuffleOrder);
    RandomTransition := Obj.Get('randomTransition', RandomTransition);

    Arr := Obj.Get('enabledTransitions', TJSONArray(nil));
    if Arr <> nil then
    begin
      EnabledTransitions.Clear;
      for I := 0 to Arr.Count - 1 do
      begin
        ItemStr := LowerCase(Trim(Arr.Strings[I]));
        if (ItemStr = '') or (ItemStr = 'none') or (ItemStr = 'random') or (ItemStr = 'sequential') then
          Continue;
        T := StrToTransition(ItemStr);
        if TransitionToStr(T) = ItemStr then
          EnabledTransitions.Add(ItemStr);
      end;
    end
    else
    begin
      LegacyTrans := LowerCase(Trim(Obj.Get('transitionStyle', '')));
      if LegacyTrans <> '' then
      begin
        EnabledTransitions.Clear;
        if LegacyTrans = 'none' then
          RandomTransition := False
        else if (LegacyTrans = 'random') or (LegacyTrans = 'sequential') then
        begin
          for T := wtFade to wtShatteredGlass do
            EnabledTransitions.Add(TransitionToStr(T));
          RandomTransition := (LegacyTrans = 'random');
        end
        else
        begin
          T := StrToTransition(LegacyTrans);
          if T <> wtNone then
            EnabledTransitions.Add(TransitionToStr(T));
          RandomTransition := False;
        end;
      end;
    end;

    if EnabledTransitions.Count = 0 then
      TransitionStyle := wtNone
    else
      TransitionStyle := StrToTransition(EnabledTransitions[0]);

    TransitionDurationMs := Obj.Get('transitionDurationMs', TransitionDurationMs);
    if TransitionDurationMs < 200 then TransitionDurationMs := 200;
    if TransitionDurationMs > 10000 then TransitionDurationMs := 10000;
    MultiMonitorMode := StrToMultiMonitor(Obj.Get('multiMonitorMode', MultiMonitorToStr(MultiMonitorMode)));

    Arr := Obj.Get('sources', TJSONArray(nil));
    if Arr <> nil then
    begin
      Sources.Clear;
      for I := 0 to Arr.Count - 1 do
      begin
        if not (Arr.Items[I] is TJSONObject) then Continue;
        SrcObj := TJSONObject(Arr.Items[I]);
        Sources.Add(TWallpaperSource.Create(
          SrcObj.Get('enabled', True),
          StrToSourceKind(SrcObj.Get('kind', 'local')),
          SrcObj.Get('target', ''),
          SrcObj.Get('sorting', 'toplist'),
          SrcObj.Get('categories', '100'),
          SrcObj.Get('purity', '100')
        ));
      end;
    end
    else
    begin
      Arr := Obj.Get('folders', TJSONArray(nil));
      if Arr <> nil then
      begin
        Sources.Clear;
        for I := 0 to Arr.Count - 1 do
          if DirectoryExists(Arr.Strings[I]) then
            AddLocalFolder(Arr.Strings[I], True);
      end;
    end;

    OverlayEnabled := Obj.Get('overlayEnabled', OverlayEnabled);
    OverlayCorner := StrToCorner(Obj.Get('overlayCorner', CornerToStr(OverlayCorner)));
    OverlayDateFormat := Obj.Get('overlayDateFormat', OverlayDateFormat);
    OverlayTimeFormat := Obj.Get('overlayTimeFormat', OverlayTimeFormat);
    OverlayShowSeconds := Obj.Get('overlayShowSeconds', OverlayShowSeconds);
    LegacyFont := Obj.Get('overlayFontName', 'Sans');
    LegacySize := Obj.Get('overlayFontSize', 32);
    OverlayTimeFontName := Obj.Get('overlayTimeFontName', LegacyFont);
    OverlayTimeFontSize := Obj.Get('overlayTimeFontSize', LegacySize);
    if OverlayTimeFontSize < 10 then OverlayTimeFontSize := 10;
    if OverlayTimeFontSize > 144 then OverlayTimeFontSize := 144;
    OverlayDateFontName := Obj.Get('overlayDateFontName', LegacyFont);
    OverlayDateFontSize := Obj.Get('overlayDateFontSize', Round(LegacySize * 0.44));
    if OverlayDateFontSize < 8 then OverlayDateFontSize := 8;
    if OverlayDateFontSize > 96 then OverlayDateFontSize := 96;
    OverlayBackdropOpacity := Byte(Obj.Get('overlayBackdropOpacity', Integer(OverlayBackdropOpacity)));
    OverlayTransparentBg := Obj.Get('overlayTransparentBg', OverlayTransparentBg);
    LegacyMargin := Obj.Get('overlayMarginPx', 40);
    OverlayMarginX := Obj.Get('overlayMarginX', LegacyMargin);
    OverlayMarginY := Obj.Get('overlayMarginY', LegacyMargin);
    if OverlayMarginX < 0 then OverlayMarginX := 0;
    if OverlayMarginX > 400 then OverlayMarginX := 400;
    if OverlayMarginY < 0 then OverlayMarginY := 0;
    if OverlayMarginY > 400 then OverlayMarginY := 400;

    DarkFilterEnabled := Obj.Get('darkFilterEnabled', DarkFilterEnabled);
    MaxLuminance := Obj.Get('maxLuminance', MaxLuminance);
    CheckIconZone := Obj.Get('checkIconZone', CheckIconZone);
    IconZoneMaxLuminance := Obj.Get('iconZoneMaxLuminance', IconZoneMaxLuminance);

    WallHavenApiKey := Obj.Get('wallHavenApiKey', WallHavenApiKey);
    WallHavenAtLeast := Obj.Get('wallHavenAtLeast', WallHavenAtLeast);
    WallHavenRatio := Obj.Get('wallHavenRatio', WallHavenRatio);
    WallHavenCategories := Obj.Get('wallHavenCategories', WallHavenCategories);
    WallHavenPurity := Obj.Get('wallHavenPurity', WallHavenPurity);
    WallHavenMaxPages := Obj.Get('wallHavenMaxPages', WallHavenMaxPages);
    if WallHavenMaxPages < 1 then WallHavenMaxPages := 1;
    if WallHavenMaxPages > 25 then WallHavenMaxPages := 25;
    WallHavenCacheDir := Obj.Get('wallHavenCacheDir', GetDefaultCacheDir);
    WallHavenMaxCached := Obj.Get('wallHavenMaxCached', WallHavenMaxCached);
    if WallHavenMaxCached < 5 then WallHavenMaxCached := 5;
    if WallHavenMaxCached > 2000 then WallHavenMaxCached := 2000;
    DailySourceRecheck := Obj.Get('dailySourceRecheck', DailySourceRecheck);
    LastDailyRecheckUtc := Obj.Get('lastDailyRecheckUtc', LastDailyRecheckUtc);

    FavoritesDir := Obj.Get('favoritesDir', GetDefaultFavoritesDir);
    BlacklistedItems.Clear;
    Arr := Obj.Get('blacklist', TJSONArray(nil));
    if Arr <> nil then
    begin
      for I := 0 to Arr.Count - 1 do
      begin
        ItemStr := Trim(Arr.Strings[I]);
        if ItemStr <> '' then
          BlacklistedItems.Add(ItemStr);
      end;
    end;

    SmartPauseFullscreen := Obj.Get('smartPauseFullscreen', SmartPauseFullscreen);
    SmartPauseOnBattery := Obj.Get('smartPauseOnBattery', SmartPauseOnBattery);
    LinuxBackend := StrToBackend(Obj.Get('linuxBackend', BackendToStr(LinuxBackend)));
    UseOpenGLEngine := Obj.Get('useOpenGLEngine', UseOpenGLEngine);
    StartMinimized := Obj.Get('startMinimized', StartMinimized);
    AutoStart := Obj.Get('autoStart', AutoStart);
  finally
    Data.Free;
    FS.Free;
  end;
end;

procedure TWallCycleConfig.Save;
var
  Obj, SrcObj, ExistingObj: TJSONObject;
  ExistingData: TJSONData;
  Arr: TJSONArray;
  I, DiskScrSec: Integer;
  Src: TWallpaperSource;
  S, CfgPath: string;
  FS: TFileStream;
begin
  // Preserve latest screensaverIntervalSeconds saved independently via /c
  // so saving desktop wallpaper settings never clobbers the screensaver timer.
  CfgPath := GetConfigFilePath;
  if FileExists(CfgPath) then
  begin
    ExistingData := nil;
    try
      FS := TFileStream.Create(CfgPath, fmOpenRead or fmShareDenyWrite);
      try
        ExistingData := GetJSON(FS);
      finally
        FS.Free;
      end;
      if ExistingData is TJSONObject then
      begin
        ExistingObj := TJSONObject(ExistingData);
        if ExistingObj.IndexOfName('screensaverIntervalSeconds') >= 0 then
        begin
          DiskScrSec := ExistingObj.Get('screensaverIntervalSeconds', ScreensaverIntervalSeconds);
          if (DiskScrSec >= 3) and (DiskScrSec <= 3600) then
            ScreensaverIntervalSeconds := DiskScrSec;
        end;
      end;
    except
      // Ignore read failure and continue saving current value
    end;
    ExistingData.Free;
  end;

  Obj := TJSONObject.Create;
  try
    Obj.Add('intervalMinutes', IntervalMinutes);
    Obj.Add('screensaverIntervalSeconds', ScreensaverIntervalSeconds);
    Obj.Add('includeSubfolders', IncludeSubfolders);
    Obj.Add('shuffleOrder', ShuffleOrder);
    if EnabledTransitions.Count = 0 then
      Obj.Add('transitionStyle', 'none')
    else if EnabledTransitions.Count = 1 then
      Obj.Add('transitionStyle', EnabledTransitions[0])
    else if RandomTransition then
      Obj.Add('transitionStyle', 'random')
    else
      Obj.Add('transitionStyle', 'sequential');

    Arr := TJSONArray.Create;
    for I := 0 to EnabledTransitions.Count - 1 do
      if Trim(EnabledTransitions[I]) <> '' then
        Arr.Add(EnabledTransitions[I]);
    Obj.Add('enabledTransitions', Arr);
    Obj.Add('randomTransition', RandomTransition);
    Obj.Add('transitionDurationMs', TransitionDurationMs);
    Obj.Add('multiMonitorMode', MultiMonitorToStr(MultiMonitorMode));

    Arr := TJSONArray.Create;
    for I := 0 to Sources.Count - 1 do
    begin
      Src := GetSource(I);
      SrcObj := TJSONObject.Create;
      SrcObj.Add('enabled', Src.Enabled);
      SrcObj.Add('kind', SourceKindToStr(Src.Kind));
      SrcObj.Add('target', Src.Target);
      SrcObj.Add('sorting', Src.Sorting);
      SrcObj.Add('categories', Src.Categories);
      SrcObj.Add('purity', Src.Purity);
      Arr.Add(SrcObj);
    end;
    Obj.Add('sources', Arr);

    Obj.Add('overlayEnabled', OverlayEnabled);
    Obj.Add('overlayCorner', CornerToStr(OverlayCorner));
    Obj.Add('overlayDateFormat', OverlayDateFormat);
    Obj.Add('overlayTimeFormat', OverlayTimeFormat);
    Obj.Add('overlayShowSeconds', OverlayShowSeconds);
    Obj.Add('overlayTimeFontName', OverlayTimeFontName);
    Obj.Add('overlayTimeFontSize', OverlayTimeFontSize);
    Obj.Add('overlayDateFontName', OverlayDateFontName);
    Obj.Add('overlayDateFontSize', OverlayDateFontSize);
    Obj.Add('overlayBackdropOpacity', Integer(OverlayBackdropOpacity));
    Obj.Add('overlayTransparentBg', OverlayTransparentBg);
    Obj.Add('overlayMarginX', OverlayMarginX);
    Obj.Add('overlayMarginY', OverlayMarginY);
    Obj.Add('overlayMarginPx', OverlayMarginX);

    Obj.Add('darkFilterEnabled', DarkFilterEnabled);
    Obj.Add('maxLuminance', MaxLuminance);
    Obj.Add('checkIconZone', CheckIconZone);
    Obj.Add('iconZoneMaxLuminance', IconZoneMaxLuminance);

    Obj.Add('wallHavenApiKey', WallHavenApiKey);
    Obj.Add('wallHavenAtLeast', WallHavenAtLeast);
    Obj.Add('wallHavenRatio', WallHavenRatio);
    Obj.Add('wallHavenCategories', WallHavenCategories);
    Obj.Add('wallHavenPurity', WallHavenPurity);
    Obj.Add('wallHavenMaxPages', WallHavenMaxPages);
    Obj.Add('wallHavenCacheDir', WallHavenCacheDir);
    Obj.Add('wallHavenMaxCached', WallHavenMaxCached);
    Obj.Add('dailySourceRecheck', DailySourceRecheck);
    Obj.Add('lastDailyRecheckUtc', LastDailyRecheckUtc);

    Obj.Add('favoritesDir', FavoritesDir);
    Arr := TJSONArray.Create;
    for I := 0 to BlacklistedItems.Count - 1 do
      if Trim(BlacklistedItems[I]) <> '' then
        Arr.Add(BlacklistedItems[I]);
    Obj.Add('blacklist', Arr);

    Obj.Add('smartPauseFullscreen', SmartPauseFullscreen);
    Obj.Add('smartPauseOnBattery', SmartPauseOnBattery);
    Obj.Add('linuxBackend', BackendToStr(LinuxBackend));
    Obj.Add('useOpenGLEngine', UseOpenGLEngine);
    Obj.Add('startMinimized', StartMinimized);
    Obj.Add('autoStart', AutoStart);

    S := Obj.FormatJSON;
    FS := TFileStream.Create(GetConfigFilePath, fmCreate);
    try
      if Length(S) > 0 then
        FS.WriteBuffer(S[1], Length(S));
    finally
      FS.Free;
    end;
  finally
    Obj.Free;
  end;
end;

procedure TWallCycleConfig.SaveScreensaverIntervalOnly(ASeconds: Integer);
var
  Path, S: string;
  FS: TFileStream;
  Data: TJSONData;
  Obj: TJSONObject;
  Idx: Integer;
begin
  if ASeconds < 3 then ASeconds := 3;
  if ASeconds > 3600 then ASeconds := 3600;
  ScreensaverIntervalSeconds := ASeconds;

  Path := GetConfigFilePath;
  if not FileExists(Path) then
  begin
    Save;
    Exit;
  end;

  Data := nil;
  try
    FS := TFileStream.Create(Path, fmOpenRead or fmShareDenyWrite);
    try
      Data := GetJSON(FS);
    finally
      FS.Free;
    end;
  except
    FreeAndNil(Data);
  end;

  if (Data = nil) or (not (Data is TJSONObject)) then
  begin
    Data.Free;
    Save;
    Exit;
  end;

  Obj := TJSONObject(Data);
  try
    Idx := Obj.IndexOfName('screensaverIntervalSeconds');
    if Idx >= 0 then
      Obj.Delete(Idx);
    Obj.Add('screensaverIntervalSeconds', ScreensaverIntervalSeconds);

    S := Obj.FormatJSON;
    FS := TFileStream.Create(Path, fmCreate);
    try
      if Length(S) > 0 then
        FS.WriteBuffer(S[1], Length(S));
    finally
      FS.Free;
    end;
  finally
    Obj.Free;
  end;
end;

{$IFDEF WINDOWS}
function GetWallCycleWinAppName: string;
begin
  // Ensures WallCycle.exe, WallCycle.scr, and Windows 8.3 short paths
  // (e.g. WALLCY~1.SCR) always share %LOCALAPPDATA%\WallCycle\wallcycle.json.
  Result := 'WallCycle';
end;

initialization
  OnGetApplicationName := @GetWallCycleWinAppName;
{$ENDIF}

end.
