{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: sqlite_api
notes:
  - this loads the pinned SQLite C API through opaque handles
  - this unit has no static SQLite link dependency
---
}
unit Opc.Store.SQLite.API;

{$mode delphi}{$H+}
{$modeswitch advancedrecords}
{$interfaces com}

interface

uses
  SysUtils;

type
  TSQLiteHandle = Pointer;
  TSQLiteResult = LongInt;
  TSQLiteDestructor = procedure(AValue: Pointer); cdecl;
  TSQLiteProgressCallback = function(AContext: Pointer): LongInt; cdecl;

  TSQLiteApi = record
    OpenV2: function(const AFileName: PAnsiChar; out ADatabase: TSQLiteHandle;
      AFlags: LongInt; const AVfs: PAnsiChar): TSQLiteResult; cdecl;
    CloseV2: function(ADatabase: TSQLiteHandle): TSQLiteResult; cdecl;
    Exec: function(ADatabase: TSQLiteHandle; const ASql: PAnsiChar;
      ACallback, AContext: Pointer; out AError: PAnsiChar): TSQLiteResult; cdecl;
    Free: procedure(ABuffer: Pointer); cdecl;
    PrepareV2: function(ADatabase: TSQLiteHandle; const ASql: PAnsiChar;
      AByteCount: LongInt; out AStatement: TSQLiteHandle;
      out ATail: PAnsiChar): TSQLiteResult; cdecl;
    Step: function(AStatement: TSQLiteHandle): TSQLiteResult; cdecl;
    Reset: function(AStatement: TSQLiteHandle): TSQLiteResult; cdecl;
    ClearBindings: function(AStatement: TSQLiteHandle): TSQLiteResult; cdecl;
    Finalize: function(AStatement: TSQLiteHandle): TSQLiteResult; cdecl;
    BindNull: function(AStatement: TSQLiteHandle; AIndex: LongInt): TSQLiteResult; cdecl;
    BindInt: function(AStatement: TSQLiteHandle; AIndex, AValue: LongInt): TSQLiteResult; cdecl;
    BindInt64: function(AStatement: TSQLiteHandle; AIndex: LongInt;
      AValue: Int64): TSQLiteResult; cdecl;
    BindDouble: function(AStatement: TSQLiteHandle; AIndex: LongInt;
      AValue: Double): TSQLiteResult; cdecl;
    BindText: function(AStatement: TSQLiteHandle; AIndex: LongInt;
      AValue: PAnsiChar; AByteCount: LongInt;
      ADestructor: TSQLiteDestructor): TSQLiteResult; cdecl;
    ColumnType: function(AStatement: TSQLiteHandle; AIndex: LongInt): LongInt; cdecl;
    ColumnInt: function(AStatement: TSQLiteHandle; AIndex: LongInt): LongInt; cdecl;
    ColumnInt64: function(AStatement: TSQLiteHandle; AIndex: LongInt): Int64; cdecl;
    ColumnDouble: function(AStatement: TSQLiteHandle; AIndex: LongInt): Double; cdecl;
    ColumnText: function(AStatement: TSQLiteHandle; AIndex: LongInt): PAnsiChar; cdecl;
    ColumnBytes: function(AStatement: TSQLiteHandle; AIndex: LongInt): LongInt; cdecl;
    ErrorMessage: function(ADatabase: TSQLiteHandle): PAnsiChar; cdecl;
    ErrorCode: function(ADatabase: TSQLiteHandle): LongInt; cdecl;
    ExtendedErrorCode: function(ADatabase: TSQLiteHandle): LongInt; cdecl;
    ExtendedResultCodes: function(ADatabase: TSQLiteHandle; AOnOff: LongInt): LongInt; cdecl;
    BusyTimeout: function(ADatabase: TSQLiteHandle; AMilliseconds: LongInt): LongInt; cdecl;
    ProgressHandler: procedure(ADatabase: TSQLiteHandle; AOpcodeCount: LongInt;
      ACallback: TSQLiteProgressCallback; AContext: Pointer); cdecl;
    Changes: function(ADatabase: TSQLiteHandle): LongInt; cdecl;
    LastInsertRowID: function(ADatabase: TSQLiteHandle): Int64; cdecl;
    LibraryVersionNumber: function: LongInt; cdecl;
    CompileOptionUsed: function(const AOptionName: PAnsiChar): LongInt; cdecl;
  end;

  ISQLiteLibrary = interface
    ['{C9C50A6A-E760-4AD0-ACED-3BF867AFAE47}']
    function Api: TSQLiteApi;
    function VersionNumber: LongInt;
    function FileName: UTF8String;
  end;

  ISQLiteStatement = interface;

  ISQLiteDatabase = interface
    ['{D67688FB-24A9-46C0-8CD6-39E835102453}']
    function Api: TSQLiteApi;
    function Handle: TSQLiteHandle;
    function ErrorText: UTF8String;
    procedure Execute(const ASql: UTF8String);
    procedure Close;
    procedure SetProgressHandler(AOpcodeCount: LongInt;
      ACallback: TSQLiteProgressCallback; AContext: Pointer);
    function Prepare(const ASql: UTF8String): ISQLiteStatement;
    function Changes: LongInt;
    function LastInsertRowID: Int64;
  end;

  ISQLiteStatement = interface
    ['{A3BFBFB2-FBA1-4F8A-9B37-06B0D385EBF1}']
    function Step: TSQLiteResult;
    procedure BindNull(AIndex: LongInt);
    procedure BindInt(AIndex, AValue: LongInt);
    procedure BindInt64(AIndex: LongInt; AValue: Int64);
    procedure BindDouble(AIndex: LongInt; AValue: Double);
    procedure BindText(AIndex: LongInt; const AValue: UTF8String);
    function ColumnType(AIndex: LongInt): LongInt;
    function ColumnInt(AIndex: LongInt): LongInt;
    function ColumnInt64(AIndex: LongInt): Int64;
    function ColumnDouble(AIndex: LongInt): Double;
    function ColumnText(AIndex: LongInt): UTF8String;
    function ColumnIsNull(AIndex: LongInt): Boolean;
    procedure Reset;
  end;

  ESQLiteError = class(Exception)
  private
    FResultCode: LongInt;
    FExtendedCode: LongInt;
  public
    constructor Create(AResultCode, AExtendedCode: LongInt; const AMessage: string);
    property ResultCode: LongInt read FResultCode;
    property ExtendedCode: LongInt read FExtendedCode;
  end;

function LoadSQLiteLibrary(const AFileName: UTF8String): ISQLiteLibrary;
function OpenSQLiteDatabase(const ALibrary: ISQLiteLibrary;
  const AFileName: UTF8String; AFlags: LongInt): ISQLiteDatabase;
function OpenSQLiteStatement(const ADatabase: ISQLiteDatabase;
  const ASql: UTF8String): ISQLiteStatement;

const
  SQLITE_OK = 0;
  SQLITE_ROW = 100;
  SQLITE_DONE = 101;
  SQLITE_INTERRUPT = 9;
  SQLITE_INTEGER = 1;
  SQLITE_FLOAT = 2;
  SQLITE_TEXT = 3;
  SQLITE_BLOB = 4;
  SQLITE_NULL = 5;
  SQLITE_OPEN_READONLY = $00000001;
  SQLITE_OPEN_READWRITE = $00000002;
  SQLITE_OPEN_CREATE = $00000004;
  SQLITE_OPEN_URI = $00000040;
  SQLITE_OPEN_NOMUTEX = $00008000;
  SQLITE_OPEN_FULLMUTEX = $00010000;

implementation

uses
  DynLibs;

type
  TSQLiteLibrary = class(TInterfacedObject, ISQLiteLibrary)
  private
    FHandle: TLibHandle;
    FApi: TSQLiteApi;
    FFileName: UTF8String;
    procedure RequireSymbol(out ATarget; const AName: AnsiString);
  public
    constructor Create(const AFileName: UTF8String);
    destructor Destroy; override;
    function Api: TSQLiteApi;
    function VersionNumber: LongInt;
    function FileName: UTF8String;
  end;

  TSQLiteDatabase = class(TInterfacedObject, ISQLiteDatabase)
  private
    FLibrary: ISQLiteLibrary;
    FApi: TSQLiteApi;
    FDatabase: TSQLiteHandle;
    procedure Check(AResult: TSQLiteResult);
  public
    constructor Create(const ALibrary: ISQLiteLibrary;
      const AFileName: UTF8String; AFlags: LongInt);
    destructor Destroy; override;
    function Api: TSQLiteApi;
    function Handle: TSQLiteHandle;
    function ErrorText: UTF8String;
    procedure Execute(const ASql: UTF8String);
    procedure Close;
    procedure SetProgressHandler(AOpcodeCount: LongInt;
      ACallback: TSQLiteProgressCallback; AContext: Pointer);
    function Prepare(const ASql: UTF8String): ISQLiteStatement;
    function Changes: LongInt;
    function LastInsertRowID: Int64;
  end;

  TSQLiteStatement = class(TInterfacedObject, ISQLiteStatement)
  private
    FDatabase: ISQLiteDatabase;
    FHandle: TSQLiteHandle;
    procedure Check(AResult: TSQLiteResult);
  public
    constructor Create(const ADatabase: ISQLiteDatabase; const ASql: UTF8String);
    destructor Destroy; override;
    function Step: TSQLiteResult;
    procedure BindNull(AIndex: LongInt);
    procedure BindInt(AIndex, AValue: LongInt);
    procedure BindInt64(AIndex: LongInt; AValue: Int64);
    procedure BindDouble(AIndex: LongInt; AValue: Double);
    procedure BindText(AIndex: LongInt; const AValue: UTF8String);
    function ColumnType(AIndex: LongInt): LongInt;
    function ColumnInt(AIndex: LongInt): LongInt;
    function ColumnInt64(AIndex: LongInt): Int64;
    function ColumnDouble(AIndex: LongInt): Double;
    function ColumnText(AIndex: LongInt): UTF8String;
    function ColumnIsNull(AIndex: LongInt): Boolean;
    procedure Reset;
  end;

const
  SQLITE_VERSION_PIN = 3054001;

function SQLiteTransientDestructor: TSQLiteDestructor;
var
  Sentinel: Pointer;
begin
  Sentinel := Pointer(PtrUInt(-1));
  Move(Sentinel, Result, SizeOf(Result));
end;

constructor ESQLiteError.Create(AResultCode, AExtendedCode: LongInt;
  const AMessage: string);
begin
  inherited Create(AMessage);
  FResultCode := AResultCode;
  FExtendedCode := AExtendedCode;
end;

procedure TSQLiteLibrary.RequireSymbol(out ATarget; const AName: AnsiString);
var
  Address: Pointer;
begin
  Address := GetProcedureAddress(FHandle, AName);
  if Address = nil then
    raise ESQLiteError.Create(-1, -1, 'SQLite library misses symbol ' + string(AName));
  Pointer(ATarget) := Address;
end;

constructor TSQLiteLibrary.Create(const AFileName: UTF8String);
begin
  inherited Create;
  if (AFileName = '') or not FileExists(string(AFileName)) then
    raise ESQLiteError.Create(-1, -1, 'SQLite library path does not name a file');
  FFileName := AFileName;
  FHandle := LoadLibrary(string(AFileName));
  if FHandle = NilHandle then
    raise ESQLiteError.Create(-1, -1, 'SQLite library could not be loaded');
  try
    RequireSymbol(FApi.OpenV2, 'sqlite3_open_v2');
    RequireSymbol(FApi.CloseV2, 'sqlite3_close_v2');
    RequireSymbol(FApi.Exec, 'sqlite3_exec');
    RequireSymbol(FApi.Free, 'sqlite3_free');
    RequireSymbol(FApi.PrepareV2, 'sqlite3_prepare_v2');
    RequireSymbol(FApi.Step, 'sqlite3_step');
    RequireSymbol(FApi.Reset, 'sqlite3_reset');
    RequireSymbol(FApi.ClearBindings, 'sqlite3_clear_bindings');
    RequireSymbol(FApi.Finalize, 'sqlite3_finalize');
    RequireSymbol(FApi.BindNull, 'sqlite3_bind_null');
    RequireSymbol(FApi.BindInt, 'sqlite3_bind_int');
    RequireSymbol(FApi.BindInt64, 'sqlite3_bind_int64');
    RequireSymbol(FApi.BindDouble, 'sqlite3_bind_double');
    RequireSymbol(FApi.BindText, 'sqlite3_bind_text');
    RequireSymbol(FApi.ColumnType, 'sqlite3_column_type');
    RequireSymbol(FApi.ColumnInt, 'sqlite3_column_int');
    RequireSymbol(FApi.ColumnInt64, 'sqlite3_column_int64');
    RequireSymbol(FApi.ColumnDouble, 'sqlite3_column_double');
    RequireSymbol(FApi.ColumnText, 'sqlite3_column_text');
    RequireSymbol(FApi.ColumnBytes, 'sqlite3_column_bytes');
    RequireSymbol(FApi.ErrorMessage, 'sqlite3_errmsg');
    RequireSymbol(FApi.ErrorCode, 'sqlite3_errcode');
    RequireSymbol(FApi.ExtendedErrorCode, 'sqlite3_extended_errcode');
    RequireSymbol(FApi.ExtendedResultCodes, 'sqlite3_extended_result_codes');
    RequireSymbol(FApi.BusyTimeout, 'sqlite3_busy_timeout');
    RequireSymbol(FApi.ProgressHandler, 'sqlite3_progress_handler');
    RequireSymbol(FApi.Changes, 'sqlite3_changes');
    RequireSymbol(FApi.LastInsertRowID, 'sqlite3_last_insert_rowid');
    RequireSymbol(FApi.LibraryVersionNumber, 'sqlite3_libversion_number');
    RequireSymbol(FApi.CompileOptionUsed, 'sqlite3_compileoption_used');
    if VersionNumber <> SQLITE_VERSION_PIN then
      raise ESQLiteError.Create(-1, -1, 'SQLite runtime version does not match the pinned version');
    if FApi.CompileOptionUsed('ENABLE_FTS5') = 0 then
      raise ESQLiteError.Create(-1, -1, 'SQLite runtime does not include FTS5');
  except
    UnloadLibrary(FHandle);
    FHandle := NilHandle;
    raise;
  end;
end;

destructor TSQLiteLibrary.Destroy;
begin
  if FHandle <> NilHandle then UnloadLibrary(FHandle);
  inherited Destroy;
end;

function TSQLiteLibrary.Api: TSQLiteApi;
begin
  Result := FApi;
end;

function TSQLiteLibrary.VersionNumber: LongInt;
begin
  Result := FApi.LibraryVersionNumber;
end;

function TSQLiteLibrary.FileName: UTF8String;
begin
  Result := FFileName;
end;

constructor TSQLiteDatabase.Create(const ALibrary: ISQLiteLibrary;
  const AFileName: UTF8String; AFlags: LongInt);
var
  Rc: TSQLiteResult;
  FileNameBytes: UTF8String;
begin
  inherited Create;
  if ALibrary = nil then
    raise ESQLiteError.Create(-1, -1, 'SQLite library is not available');
  FLibrary := ALibrary;
  FApi := FLibrary.Api;
  FileNameBytes := AFileName;
  Rc := FApi.OpenV2(PAnsiChar(FileNameBytes), FDatabase, AFlags, nil);
  if Rc <> SQLITE_OK then begin
    if FDatabase <> nil then FApi.CloseV2(FDatabase);
    FDatabase := nil;
    raise ESQLiteError.Create(Rc, Rc, 'SQLite open failed for ' + string(AFileName));
  end;
  Check(FApi.ExtendedResultCodes(FDatabase, 1));
  Check(FApi.BusyTimeout(FDatabase, 5000));
end;

destructor TSQLiteDatabase.Destroy;
begin
  if FDatabase <> nil then begin
    try Close except end;
  end;
  FLibrary := nil;
  inherited Destroy;
end;

procedure TSQLiteDatabase.Close;
var
  Rc: TSQLiteResult;
  DatabaseHandle: TSQLiteHandle;
begin
  if FDatabase = nil then Exit;
  DatabaseHandle := FDatabase;
  Rc := FApi.CloseV2(DatabaseHandle);
  if Rc <> SQLITE_OK then
    raise ESQLiteError.Create(Rc, FApi.ExtendedErrorCode(DatabaseHandle),
      string(ErrorText));
  FDatabase := nil;
end;

procedure TSQLiteDatabase.SetProgressHandler(AOpcodeCount: LongInt;
  ACallback: TSQLiteProgressCallback; AContext: Pointer);
begin
  if FDatabase = nil then
    raise ESQLiteError.Create(-1, -1, 'SQLite database is closed');
  FApi.ProgressHandler(FDatabase, AOpcodeCount, ACallback, AContext);
end;

procedure TSQLiteDatabase.Check(AResult: TSQLiteResult);
begin
  if AResult <> SQLITE_OK then
    raise ESQLiteError.Create(AResult, FApi.ExtendedErrorCode(FDatabase), string(ErrorText));
end;

function TSQLiteDatabase.Api: TSQLiteApi;
begin
  Result := FApi;
end;

function TSQLiteDatabase.Handle: TSQLiteHandle;
begin
  Result := FDatabase;
end;

function TSQLiteDatabase.ErrorText: UTF8String;
var
  P: PAnsiChar;
begin
  if FDatabase = nil then Exit('SQLite database is closed');
  P := FApi.ErrorMessage(FDatabase);
  if P = nil then Result := 'SQLite operation failed'
  else Result := UTF8String(P);
end;

procedure TSQLiteDatabase.Execute(const ASql: UTF8String);
var
  Rc: TSQLiteResult;
  ErrorTextPointer: PAnsiChar;
  SqlBytes: UTF8String;
  MessageText: UTF8String;
begin
  SqlBytes := ASql;
  ErrorTextPointer := nil;
  Rc := FApi.Exec(FDatabase, PAnsiChar(SqlBytes), nil, nil, ErrorTextPointer);
  if ErrorTextPointer <> nil then begin
    MessageText := UTF8String(ErrorTextPointer);
    FApi.Free(ErrorTextPointer);
  end else
    MessageText := ErrorText;
  if Rc <> SQLITE_OK then
    raise ESQLiteError.Create(Rc, FApi.ExtendedErrorCode(FDatabase), string(MessageText));
end;

function TSQLiteDatabase.Prepare(const ASql: UTF8String): ISQLiteStatement;
begin
  Result := TSQLiteStatement.Create(Self as ISQLiteDatabase, ASql);
end;

function TSQLiteDatabase.Changes: LongInt;
begin
  Result := FApi.Changes(FDatabase);
end;

function TSQLiteDatabase.LastInsertRowID: Int64;
begin
  Result := FApi.LastInsertRowID(FDatabase);
end;

constructor TSQLiteStatement.Create(const ADatabase: ISQLiteDatabase;
  const ASql: UTF8String);
var
  SqlBytes: UTF8String;
  Tail: PAnsiChar;
  Rc: TSQLiteResult;
begin
  inherited Create;
  if ADatabase = nil then
    raise ESQLiteError.Create(-1, -1, 'SQLite database is not available');
  FDatabase := ADatabase;
  SqlBytes := ASql;
  Tail := nil;
  Rc := FDatabase.Api.PrepareV2(FDatabase.Handle, PAnsiChar(SqlBytes),
    Length(SqlBytes), FHandle, Tail);
  if Rc <> SQLITE_OK then
    raise ESQLiteError.Create(Rc, FDatabase.Api.ExtendedErrorCode(FDatabase.Handle),
      string(FDatabase.ErrorText));
  if FHandle = nil then
    raise ESQLiteError.Create(-1, -1, 'SQLite statement is empty');
end;

destructor TSQLiteStatement.Destroy;
begin
  if FHandle <> nil then begin
    FDatabase.Api.Finalize(FHandle);
    FHandle := nil;
  end;
  FDatabase := nil;
  inherited Destroy;
end;

procedure TSQLiteStatement.Check(AResult: TSQLiteResult);
begin
  if AResult <> SQLITE_OK then
    raise ESQLiteError.Create(AResult,
      FDatabase.Api.ExtendedErrorCode(FDatabase.Handle), string(FDatabase.ErrorText));
end;

function TSQLiteStatement.Step: TSQLiteResult;
begin
  Result := FDatabase.Api.Step(FHandle);
  if (Result <> SQLITE_ROW) and (Result <> SQLITE_DONE) then
    raise ESQLiteError.Create(Result,
      FDatabase.Api.ExtendedErrorCode(FDatabase.Handle), string(FDatabase.ErrorText));
end;

procedure TSQLiteStatement.BindNull(AIndex: LongInt);
begin
  Check(FDatabase.Api.BindNull(FHandle, AIndex));
end;

procedure TSQLiteStatement.BindInt(AIndex, AValue: LongInt);
begin
  Check(FDatabase.Api.BindInt(FHandle, AIndex, AValue));
end;

procedure TSQLiteStatement.BindInt64(AIndex: LongInt; AValue: Int64);
begin
  Check(FDatabase.Api.BindInt64(FHandle, AIndex, AValue));
end;

procedure TSQLiteStatement.BindDouble(AIndex: LongInt; AValue: Double);
begin
  Check(FDatabase.Api.BindDouble(FHandle, AIndex, AValue));
end;

procedure TSQLiteStatement.BindText(AIndex: LongInt; const AValue: UTF8String);
var
  ValueBytes: UTF8String;
  EmptyByte: AnsiChar;
  ValuePointer: PAnsiChar;
begin
  ValueBytes := AValue;
  EmptyByte := #0;
  if Length(ValueBytes) = 0 then ValuePointer := @EmptyByte
  else ValuePointer := PAnsiChar(ValueBytes);
  Check(FDatabase.Api.BindText(FHandle, AIndex, ValuePointer,
    Length(ValueBytes), SQLiteTransientDestructor));
end;

function TSQLiteStatement.ColumnType(AIndex: LongInt): LongInt;
begin
  Result := FDatabase.Api.ColumnType(FHandle, AIndex);
end;

function TSQLiteStatement.ColumnInt(AIndex: LongInt): LongInt;
begin
  Result := FDatabase.Api.ColumnInt(FHandle, AIndex);
end;

function TSQLiteStatement.ColumnInt64(AIndex: LongInt): Int64;
begin
  Result := FDatabase.Api.ColumnInt64(FHandle, AIndex);
end;

function TSQLiteStatement.ColumnDouble(AIndex: LongInt): Double;
begin
  Result := FDatabase.Api.ColumnDouble(FHandle, AIndex);
end;

function TSQLiteStatement.ColumnText(AIndex: LongInt): UTF8String;
var
  P: PAnsiChar;
  ByteCount: LongInt;
begin
  if ColumnIsNull(AIndex) then Exit('');
  P := FDatabase.Api.ColumnText(FHandle, AIndex);
  ByteCount := FDatabase.Api.ColumnBytes(FHandle, AIndex);
  SetLength(Result, ByteCount);
  if ByteCount > 0 then Move(P^, Result[1], ByteCount);
end;

function TSQLiteStatement.ColumnIsNull(AIndex: LongInt): Boolean;
begin
  Result := ColumnType(AIndex) = SQLITE_NULL;
end;

procedure TSQLiteStatement.Reset;
begin
  Check(FDatabase.Api.Reset(FHandle));
  Check(FDatabase.Api.ClearBindings(FHandle));
end;

function LoadSQLiteLibrary(const AFileName: UTF8String): ISQLiteLibrary;
begin
  Result := TSQLiteLibrary.Create(AFileName);
end;

function OpenSQLiteDatabase(const ALibrary: ISQLiteLibrary;
  const AFileName: UTF8String; AFlags: LongInt): ISQLiteDatabase;
begin
  Result := TSQLiteDatabase.Create(ALibrary, AFileName, AFlags);
end;

function OpenSQLiteStatement(const ADatabase: ISQLiteDatabase;
  const ASql: UTF8String): ISQLiteStatement;
begin
  Result := TSQLiteStatement.Create(ADatabase, ASql);
end;

end.
