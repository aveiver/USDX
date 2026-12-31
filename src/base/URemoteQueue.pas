{
  URemoteQueue - the game's side of the phone song queue (ui-v2).

  A small web server (remote/karaoke_remote.py) lets guests on the same
  network queue songs from their phones. The two sides only share plain
  text files in <game user dir>/remote:

    written here                      written by the server
    ------------                      ---------------------
    songs.tsv       the song list     queue.txt  qid<TAB>key<TAB>title<TAB>artist
    nowplaying.txt  what's on now     url.txt    address to show on the TV
    claims/<qid>    "started this"    qr.txt     QR code of that address (0/1 rows)

  A song's key is its full .txt path, so it survives restarts.
}
unit URemoteQueue;

interface

{$IFDEF FPC}
  {$MODE Delphi}
{$ENDIF}

{$I switches.inc}

uses
  USong;

type
  TRemoteItem = record
    QID:    UTF8String;
    Key:    UTF8String;
    Title:  UTF8String;
    Artist: UTF8String;
    By:     UTF8String;   // name of the person who asked for it ('' if none)
  end;

// re-reads the shared files (at most once a second; cheap to call every frame)
procedure RemotePoll;

// songs waiting, in order (already started ones are left out)
function RemoteQueueCount: integer;
function RemoteQueueItem(Index: integer): TRemoteItem;

// address guests open, and its QR code ('' / size 0 while the server is off)
function RemoteURL: UTF8String;
function RemoteQRSize: integer;
function RemoteQRDark(X, Y: integer): boolean;
// draws the QR code (white tile, quiet zone) on the Midnight virtual canvas;
// does nothing while there's no address
procedure RemoteDrawQR(X, Y, Size, Radius: single);

// writes songs.tsv for the server (skipped when nothing changed)
procedure RemoteExportSongs;

// tells the server what's being sung; Song = nil when nothing is
procedure RemoteNowPlaying(Song: TSong; Elapsed, Duration: real);

// true when the next queued song can be started right now
function RemoteCanStart: boolean;

// starts the next queued song (fades to the singing screen)
function RemoteStartNext: boolean;

// CatSongs index of the song that would start next (-1 if none)
function RemoteNextSongIndex: integer;

implementation

uses
  Classes,
  SysUtils,
  {$IFDEF MSWINDOWS}
  process,
  {$ENDIF}
  sdl2,
  UDisplay,
  UGraphic,
  ULog,
  UModernUI,
  UMusic,
  UNote,
  UPath,
  UPlatform,
  UScreenSong,
  USongs;

var
  Queue:       array of TRemoteItem;
  Claimed:     TStringList = nil;   // qids we started this session
  QR:          TStringList = nil;
  URL:         UTF8String = '';
  LastPoll:    cardinal = 0;
  LastAddr:    cardinal = 0;
  ExportCount: integer = -1;
  NowKey:      UTF8String = '';
  NowHasDur:   boolean = false;
  KeyIndex:    TStringList = nil;   // song key -> CatSongs index
  KeyCount:    integer = -1;
  // set when a queued song has been started; the screen we're leaving keeps
  // drawing during the fade and must not start the one after it as well
  StartedTick: cardinal = 0;

function RemoteDir: UTF8String;
begin
  Result := IncludeTrailingPathDelimiter(Platform.GetGameUserPath.Append('remote').ToNative);
end;

function SongKey(Song: TSong): UTF8String;
begin
  Result := Song.Path.Append(Song.FileName).ToNative;
end;

function Clean(const S: UTF8String): UTF8String;
begin
  Result := StringReplace(S, #9, ' ', [rfReplaceAll]);
  Result := StringReplace(Result, #13, ' ', [rfReplaceAll]);
  Result := StringReplace(Result, #10, ' ', [rfReplaceAll]);
end;

procedure SaveAtomic(List: TStringList; const FileName: UTF8String);
begin
  try
    ForceDirectories(RemoteDir);
    List.SaveToFile(FileName + '.tmp');
    if FileExists(FileName) then
      DeleteFile(FileName);
    RenameFile(FileName + '.tmp', FileName);
  except
    // the queue is a bonus; never let it stop the game
  end;
end;

{$IFDEF MSWINDOWS}
var
  ServerTried: boolean = false;
  Server:      TProcess = nil;

// On Linux deploy/launch-ui-v2.sh starts the queue server. Windows has no
// such launcher, so the game starts it itself - if Python is installed -
// and stops it again when the game closes.
procedure StartServer;
var
  Base, Script, Py: UTF8String;
  UseLauncher: boolean;
begin
  if ServerTried then
    Exit;
  ServerTried := true;
  try
    Base := ExtractFilePath(ParamStr(0));
    Script := Base + 'remote\karaoke_remote.py';
    if not FileExists(Script) then
      Script := Base + '..\remote\karaoke_remote.py';
    if not FileExists(Script) then
    begin
      Log.LogWarn('Phone queue: remote\karaoke_remote.py not found', 'StartServer');
      Exit;
    end;
    // pythonw = Python without a console window; pyw = the py launcher's
    Py := ExeSearch('pythonw.exe', GetEnvironmentVariable('PATH'));
    UseLauncher := false;
    if (Py = '') then
    begin
      Py := ExeSearch('pyw.exe', GetEnvironmentVariable('PATH'));
      UseLauncher := Py <> '';
    end;
    if (Py = '') then
    begin
      Log.LogWarn('Phone queue: Python not found - install it from python.org to use the phone queue',
        'StartServer');
      Exit;
    end;
    ForceDirectories(RemoteDir);
    Server := TProcess.Create(nil);
    Server.Executable := Py;
    if UseLauncher then
      Server.Parameters.Add('-3');
    Server.Parameters.Add(Script);
    Server.Parameters.Add('--dir');
    Server.Parameters.Add(ExcludeTrailingPathDelimiter(RemoteDir));
    Server.Options := [poNoConsole];
    Server.Execute;
    Log.LogStatus('Phone queue server started: ' + Py + ' ' + Script, 'StartServer');
  except
    on E: Exception do
      Log.LogWarn('Phone queue server could not start: ' + E.Message, 'StartServer');
  end;
end;
{$ENDIF}

procedure EnsureLists;
begin
  {$IFDEF MSWINDOWS}
  StartServer;
  {$ENDIF}
  if (Claimed = nil) then
  begin
    Claimed := TStringList.Create;
    Claimed.Sorted := true;
    Claimed.Duplicates := dupIgnore;
  end;
  if (QR = nil) then
    QR := TStringList.Create;
end;

// splits one queue line on tabs (no quoting, unlike TStringList)
function SplitLine(const Line: UTF8String; out Item: TRemoteItem): boolean;
var
  Fields: array[0..4] of UTF8String;
  I, N, Start: integer;
begin
  N := 0;
  Start := 1;
  for I := 1 to Length(Line) + 1 do
    if (I > Length(Line)) or (Line[I] = #9) then
    begin
      if (N <= 4) then
        Fields[N] := Copy(Line, Start, I - Start);
      Inc(N);
      Start := I + 1;
    end;
  Result := (N >= 4) and (Fields[0] <> '');
  if Result then
  begin
    Item.QID := Fields[0];
    Item.Key := Fields[1];
    Item.Title := Fields[2];
    Item.Artist := Fields[3];
    if (N >= 5) then
      Item.By := Fields[4]
    else
      Item.By := '';
  end;
end;

procedure ReadQueue;
var
  L: TStringList;
  I: integer;
  FileName: UTF8String;
  Item: TRemoteItem;
begin
  // the file is tiny, so just read it again (FileAge is only 2 s precise)
  FileName := RemoteDir + 'queue.txt';
  SetLength(Queue, 0);
  if not FileExists(FileName) then
    Exit;

  L := TStringList.Create;
  try
    try
      L.LoadFromFile(FileName);
    except
      Exit;
    end;
    for I := 0 to L.Count - 1 do
      if SplitLine(L[I], Item) then
      begin
        SetLength(Queue, Length(Queue) + 1);
        Queue[High(Queue)] := Item;
      end;
  finally
    L.Free;
  end;
end;

procedure ReadAddress;
var
  L: TStringList;
begin
  L := TStringList.Create;
  try
    URL := '';
    QR.Clear;
    try
      if FileExists(RemoteDir + 'url.txt') then
      begin
        L.LoadFromFile(RemoteDir + 'url.txt');
        if (L.Count > 0) then
          URL := Trim(L[0]);
      end;
      if (URL <> '') and FileExists(RemoteDir + 'qr.txt') then
        QR.LoadFromFile(RemoteDir + 'qr.txt');
    except
      URL := '';
      QR.Clear;
    end;
    // drop a half-written code
    if (QR.Count > 0) and (Length(QR[0]) <> QR.Count) then
      QR.Clear;
  finally
    L.Free;
  end;
end;

procedure RemotePoll;
var
  Tick: cardinal;
begin
  EnsureLists;
  Tick := SDL_GetTicks();
  if (LastPoll <> 0) and (Tick - LastPoll < 1000) then
    Exit;
  LastPoll := Tick;
  ReadQueue;
  if (LastAddr = 0) or (Tick - LastAddr > 10000) then
  begin
    LastAddr := Tick;
    ReadAddress;
  end;
end;

// still to come: not started by us, and not the song on screen right now
function Waiting(Index: integer): boolean;
begin
  Result := ((Claimed = nil) or (Claimed.IndexOf(Queue[Index].QID) < 0)) and
            ((NowKey = '') or (Queue[Index].Key <> NowKey));
end;

function RemoteQueueCount: integer;
var
  I: integer;
begin
  Result := 0;
  for I := 0 to High(Queue) do
    if Waiting(I) then
      Inc(Result);
end;

function RemoteQueueItem(Index: integer): TRemoteItem;
var
  I, N: integer;
begin
  N := 0;
  for I := 0 to High(Queue) do
    if Waiting(I) then
    begin
      if (N = Index) then
      begin
        Result := Queue[I];
        Exit;
      end;
      Inc(N);
    end;
  Result.QID := '';
  Result.Key := '';
  Result.Title := '';
  Result.Artist := '';
  Result.By := '';
end;

function RemoteURL: UTF8String;
begin
  Result := URL;
end;

function RemoteQRSize: integer;
begin
  if (QR = nil) then
    Result := 0
  else
    Result := QR.Count;
end;

function RemoteQRDark(X, Y: integer): boolean;
begin
  Result := (QR <> nil) and (Y >= 0) and (Y < QR.Count) and (X >= 0) and
            (X < Length(QR[Y])) and (QR[Y][X + 1] = '1');
end;

procedure RemoteDrawQR(X, Y, Size, Radius: single);
var
  N, Row, Col, Run: integer;
  Cell: single;
begin
  N := RemoteQRSize;
  if (N = 0) or (URL = '') then
    Exit;
  MFillRound(X, Y, Size, Size, Radius, MColor($FFFFFF), 1);
  Cell := Size / (N + 4);   // quiet zone of 2 modules
  for Row := 0 to N - 1 do
  begin
    Col := 0;
    while (Col < N) do
      if RemoteQRDark(Col, Row) then
      begin
        Run := Col;
        while (Col < N) and RemoteQRDark(Col, Row) do
          Inc(Col);
        MFillRect(X + (Run + 2) * Cell, Y + (Row + 2) * Cell,
                  (Col - Run) * Cell + 0.3, Cell + 0.3, MColor($000000), 1);
      end
      else
        Inc(Col);
  end;
end;

procedure RemoteExportSongs;
var
  L: TStringList;
  I, Count: integer;
  S: TSong;
  Cover: UTF8String;
  Duet: char;
begin
  if (CatSongs = nil) then
    Exit;
  Count := Length(CatSongs.Song);
  if (Count = ExportCount) then
    Exit;
  L := TStringList.Create;
  try
    try
      for I := 0 to High(CatSongs.Song) do
      begin
        S := CatSongs.Song[I];
        if S.Main then
          Continue;
        Cover := '';
        if S.Cover.IsSet then
          Cover := S.Path.Append(S.Cover).ToNative;
        if S.isDuet then
          Duet := '1'
        else
          Duet := '0';
        L.Add(Clean(SongKey(S)) + #9 + Clean(S.Title) + #9 + Clean(S.Artist) + #9 +
              IntToStr(S.Year) + #9 + Duet + #9 + Clean(Cover));
      end;
      SaveAtomic(L, RemoteDir + 'songs.tsv');
      ExportCount := Count;
    except
    end;
  finally
    L.Free;
  end;
end;

procedure Claim(const QID: UTF8String); forward;

procedure RemoteNowPlaying(Song: TSong; Elapsed, Duration: real);
var
  L: TStringList;
  Key: UTF8String;
  I: integer;
begin
  if (Song = nil) then
    Key := ''
  else
  begin
    Key := SongKey(Song);
    StartedTick := 0;   // the started song is on screen now
  end;
  // write when the song changes, and once more when its length is known
  if (Key = NowKey) and ((Key = '') or NowHasDur or (Duration <= 0)) then
    Exit;
  // a queued song that got started some other way (picked from the song
  // list) is taken off the queue so it doesn't come round again
  if (Key <> '') and (Key <> NowKey) then
    for I := 0 to High(Queue) do
      if (Queue[I].Key = Key) and ((Claimed = nil) or (Claimed.IndexOf(Queue[I].QID) < 0)) then
      begin
        Claim(Queue[I].QID);
        Break;
      end;
  NowKey := Key;
  NowHasDur := Duration > 0;

  L := TStringList.Create;
  try
    if (Song = nil) then
      L.Add('state=idle')
    else
    begin
      // the server takes the start time from this file's modification time
      L.Add('state=playing');
      L.Add('key=' + Clean(Key));
      L.Add('title=' + Clean(Song.Title));
      L.Add('artist=' + Clean(Song.Artist));
      L.Add('elapsed=' + IntToStr(Round(Elapsed)));
      L.Add('duration=' + IntToStr(Round(Duration)));
    end;
    SaveAtomic(L, RemoteDir + 'nowplaying.txt');
  finally
    L.Free;
  end;
end;

procedure Claim(const QID: UTF8String);
var
  F: TFileStream;
begin
  EnsureLists;
  Claimed.Add(QID);
  try
    ForceDirectories(RemoteDir + 'claims');
    F := TFileStream.Create(RemoteDir + 'claims' + PathDelim + QID, fmCreate);
    F.Free;
  except
  end;
end;

procedure BuildKeyIndex;
var
  J: integer;
begin
  if (KeyIndex <> nil) and (KeyCount = Length(CatSongs.Song)) then
    Exit;
  if (KeyIndex = nil) then
  begin
    KeyIndex := TStringList.Create;
    KeyIndex.Sorted := true;
    KeyIndex.Duplicates := dupIgnore;
    KeyIndex.CaseSensitive := true;
  end;
  KeyIndex.Clear;
  for J := 0 to High(CatSongs.Song) do
    if not CatSongs.Song[J].Main then
      KeyIndex.AddObject(SongKey(CatSongs.Song[J]), TObject(PtrInt(J)));
  KeyCount := Length(CatSongs.Song);
end;

// first waiting item that maps to a song we have; unknown songs are dropped
function NextSong(out SongIndex: integer): boolean;
var
  I, K: integer;
begin
  Result := false;
  SongIndex := -1;
  BuildKeyIndex;
  for I := 0 to High(Queue) do
  begin
    if not Waiting(I) then
      Continue;
    if KeyIndex.Find(Queue[I].Key, K) then
    begin
      SongIndex := integer(PtrInt(KeyIndex.Objects[K]));
      Result := (SongIndex >= 0) and (SongIndex <= High(CatSongs.Song));
      if Result then
        Exit;
    end;
    Claim(Queue[I].QID);   // song no longer here: take it off the queue
  end;
end;

function RemoteCanStart: boolean;
var
  Idx: integer;
begin
  // one start at a time (safety timeout in case the song never loads)
  if (StartedTick <> 0) and (SDL_GetTicks() - StartedTick < 15000) then
  begin
    Result := false;
    Exit;
  end;
  Result := (CatSongs <> nil) and (RemoteQueueCount > 0) and (PlayersPlay >= 1) and
            (Length(Player) >= PlayersPlay) and (ScreenSong <> nil) and
            (ScreenSong.Mode = smNormal) and NextSong(Idx);
end;

function RemoteNextSongIndex: integer;
begin
  if (CatSongs = nil) or (RemoteQueueCount = 0) or not NextSong(Result) then
    Result := -1;
end;

function RemoteStartNext: boolean;
var
  I, Idx: integer;
begin
  Result := false;
  if not RemoteCanStart or not NextSong(Idx) then
    Exit;
  for I := 0 to High(Queue) do
    if Waiting(I) then
    begin
      Claim(Queue[I].QID);
      Break;
    end;

  StartedTick := SDL_GetTicks();
  if (StartedTick = 0) then
    StartedTick := 1;
  Log.LogStatus('Starting queued song: ' + CatSongs.Song[Idx].Artist + ' - ' +
    CatSongs.Song[Idx].Title, 'RemoteStartNext');
  // leave the audio the way the song list leaves it (TScreenSong.OnHide):
  // the score screen's replay is stopped and the volume back at 100%
  AudioPlayback.SetVolume(1.0);
  AudioPlayback.Stop;
  ScreenSong.StopMusicPreview;
  ScreenSong.StopVideoPreview;
  ScreenSong.Mode := smNormal;
  CatSongs.Selected := Idx;
  Display.FadeTo(@ScreenSing);
  Result := true;
end;

finalization
  {$IFDEF MSWINDOWS}
  // the game is closing: stop the queue server it started
  if (Server <> nil) then
  begin
    try
      if Server.Running then
        Server.Terminate(0);
    except
    end;
    Server.Free;
  end;
  {$ENDIF}
  Claimed.Free;
  QR.Free;
  KeyIndex.Free;
end.
