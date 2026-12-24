unit lyn_auth;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, StrUtils, DateUtils, Math, contnrs, regexpr,
  lyn_types, lyn_crypto, lyn_config, lyn_db, lyn_http, lyn_html;

type
  TLynGateFunc = function(const User, Resource: TLynVal): Boolean;

  TLynPermDef = record
    Key: AnsiString;
    LabelText: AnsiString;
    GroupName: AnsiString;
  end;

  TLynSessionState = record
    SessionId: AnsiString;
    Data: TLynVal;
    Loaded: Boolean;
    Dirty: Boolean;
    Stored: Boolean;          // it was there when the request came
    User: TLynVal;            // what LynAuthProvider said, once per request
    UserRead: Boolean;
    Keys: TLynVal;            // what the account may do, as long as nobody changed it
    KeysOf: Int64;
  end;

  { The account with this id as it is now, or LynNull when it is gone }
  TLynUserFn = function(const UserId: TLynVal): TLynVal;

threadvar
  GSession: TLynSessionState;

// Persistent Sessions
procedure LynSessionReset;
{ Not needed: the first look at the session reads it. A request that asks for nobody reads nothing }
procedure LynSessionLoad(const Req: TLynRequest);
procedure LynSessionSave;
procedure LynSessionRegenerate;
procedure LynSessionDestroy;
{ Whether this request looked at the session }
function LynSessionUsed: Boolean;
function LynSessionGet(const Key: AnsiString; const Def: TLynVal): TLynVal; overload;
function LynSessionGet(const Key: AnsiString): TLynVal; overload;
procedure LynSessionSet(const Key: AnsiString; const Val: TLynVal);
procedure LynSessionDelete(const Key: AnsiString);
{ Ends the sessions of an account, on every device: after a new password, a changed role. KeepCurrent: not this one }
procedure LynInvalidateUserSessions(const UserId: AnsiString; KeepCurrent: Boolean = False);
{ Quick sign-in, without a password: only while developing, for a visitor at this computer, and as long as no admin
  password is configured. A session marked with _by = quick ends as soon as this no longer holds }
function LynQuickSignInAllowed(const Req: TLynRequest; const Cfg: TLynConfig; out Why: AnsiString): Boolean;

// Auth helpers
{ With a provider, a session only says who somebody is; role and permissions are read again for every request.
  Without one, they are what LynAuthLogin got, until LynInvalidateUserSessions }
procedure LynAuthProvider(Fn: TLynUserFn);
procedure LynAuthLogin(const User: TLynVal);
procedure LynAuthLogout;
function LynAuthUser: TLynVal;
function LynAuthId: TLynVal;
function LynAuthCheck: Boolean;
{ Whether LynAuthProvider reads the account again for each request }
function LynAuthHasProvider: Boolean;
{ Signs in as somebody without a password: Lyn Studio, and the demo buttons of an app in development. False: Why not }
function LynAuthQuick(const Req: TLynRequest; const Cfg: TLynConfig; const User: TLynVal; out Why: AnsiString): Boolean;
{ The same for the demo accounts of an app: whether its buttons may be there now, and what they call }
function LynAuthDemoAllowed: Boolean;
function LynAuthDemo(const User: TLynVal): Boolean;
{ The password of the accounts an example makes. In production the known word is a hole, so there it is DEMO_PASSWORD, or
  one that nobody knows }
function LynDemoPassword(const Known: AnsiString): AnsiString;
procedure LynAuthImpersonate(const TargetUser: TLynVal);
procedure LynAuthStopImpersonating;
function LynAuthIsImpersonating: Boolean;
function LynAuthImpersonatorId: TLynVal;
{ The app's own table of accounts: users, members or staff; '' when there is none. An error of the database is one }
function LynAccountsTable: AnsiString;
{ -> id, name, email, role. Raises when the table can't be read }
function LynAuthListAccounts(Limit: Integer = 50): TLynVal;
{ The same for one; the role is null when the table has no such column }
function LynAuthFindAccount(const Id: AnsiString): TLynVal;

// Granular RBAC Permissions & Gates
procedure LynPermRegister(const Key, LabelText, GroupName: AnsiString);
procedure LynPermGrantRole(const Role, PermKey: AnsiString);
procedure LynPermRevokeRole(const Role, PermKey: AnsiString);
procedure LynPermGrantUser(const UserId, PermKey: AnsiString);
function LynPermUserKeys(const User: TLynVal): TLynVal;
procedure LynPermEnsureTables;
function LynPermDiscoverAll: TLynVal;
function LynPermSaveCustom(const Key, LabelText, Category, Desc: AnsiString): TLynVal;
function LynPermDeleteCustom(const Key: AnsiString): Boolean;
function LynPermListRoles: TLynVal;
{ Id: nothing for a new one. An id that nobody has is a 422 }
function LynPermSaveRole(const Id: TLynVal; const Name, Slug, Desc: AnsiString; const Perms: TLynVal): TLynVal;
function LynPermDeleteRole(const Id: TLynVal): Boolean;
function LynPermListGroups: TLynVal;
function LynPermSaveGroup(const Id: TLynVal; const Name, Slug, Desc: AnsiString; const RoleIds, MemberIds: TLynVal): TLynVal;
function LynPermDeleteGroup(const Id: TLynVal): Boolean;
{ LynNull for an id that no account has }
function LynPermInspectUser(const UserId: AnsiString): TLynVal;
{ Whether one of these permissions (*, tasks.*, tasks.edit) covers Key; Key may name several: a|b }
function LynPermCovers(const Keys: TLynVal; const Key: AnsiString): Boolean;
function is_allowed(const PermKey: AnsiString): Boolean;
function isAllowed(const PermKey: AnsiString): Boolean;
function can(const PermKey: AnsiString): Boolean;
procedure LynGateDefine(const Ability: AnsiString; Fn: TLynGateFunc);
function LynGateAllows(const Ability: AnsiString; const Resource: TLynVal): Boolean;
procedure LynAuthorize(const Ability: AnsiString; const Resource: TLynVal);

// Sliding-window Rate Limiter
function LynRateLimitAllow(const BucketKey: AnsiString; MaxHits, WindowSec: Integer; out RetryAfter: Integer): Boolean;
procedure LynRateLimitClear;

// Validation
{ Rules: 'required|email|max:120' for each field. Gives back only the fields that have rules, int and numeric ones as
  numbers; otherwise a 422 with what is wrong with each field. A rule that doesn't exist is an error of the app }
function LynValidate(const Data: TLynVal; const Rules: TLynVal): TLynVal;

// OAuth 2.0 with PKCE (S256)
{ Where to send the visitor. State and verifier stay in the session, for ten minutes and one answer }
function LynOAuthStart(const Provider, AuthEndpoint, ClientId, RedirectUri, Scope: AnsiString): AnsiString;
{ For the page that the provider sends the visitor back to: checks the state against the session, exchanges the code
  and gives back the provider's answer (access_token ...). AllowLocal: a provider on this network, e.g. in a test }
function LynOAuthFinish(const Provider, TokenEndpoint, ClientId, ClientSecret, RedirectUri: AnsiString; AllowLocal: Boolean = False): TLynVal;
{ The e-mail address of a userinfo answer, or '' when the provider doesn't say that it is verified: only a verified one
  may be matched with an account }
function LynOAuthEmail(const UserInfo: TLynVal): AnsiString;
{ The provider's id of this person, from "sub" or "id" (or Key): text. 502 when there is none: two people without an
  id would be the same one }
function LynOAuthId(const UserInfo: TLynVal; const Key: AnsiString = ''): AnsiString;
{ The parts by themselves: who uses this keeps State and Verifier in the session and compares State }
function LynOAuthAuthorizeUrl(const AuthEndpoint, ClientId, RedirectUri, Scope: AnsiString; out State, Verifier: AnsiString): AnsiString;

implementation

uses
  lyn_fetch;

type
  TGateEntry = record
    Name: AnsiString;
    Fn: TLynGateFunc;
  end;

  TRateBucket = class
    Hits: array of QWord;     // when, in milliseconds since the computer started: setting the clock changes nothing
    Until_: QWord;
  end;

var
  GAuthLock: TRTLCriticalSection;
  GPermDefs: array of TLynPermDef;
  GRolePerms: TLynVal; // role -> array of keys
  GUserPerms: TLynVal; // user_id -> array of keys
  GGates: array of TGateEntry;
  GRateBuckets: TFPHashObjectList;
  GSessMem: TLynVal;   // the sessions of an app without a database
  GProvider: TLynUserFn = nil;

{ A statement about sessions. The table is made when it turns out to be missing, not looked for in every request }
function OfSessions(const Sql: AnsiString; const Params: array of TLynVal; Rows: Boolean): TLynVal;

  function Ask: TLynVal;
  begin
    if Rows then Result := LynDbInstance.QueryOne(Sql, Params) else Result := LynInt(LynDbInstance.Exec(Sql, Params));
  end;

begin
  try
    Result := Ask;
  except
    on E: ELynDbError do
    begin
      if Pos('no such table: _lyn_sessions', E.Message) = 0 then raise;
      LynDbInstance.Exec('CREATE TABLE IF NOT EXISTS _lyn_sessions (id TEXT PRIMARY KEY, user_id TEXT, data TEXT NOT NULL, updated_at INTEGER NOT NULL)');
      Result := Ask;
    end;
  end;
end;

procedure LynSessionReset;
begin
  GSession := Default(TLynSessionState);
  GSession.Data := LynObj;
end;

const
  SESSION_IDLE = 7 * 86400;   // unused for so long: over
  SESSION_LIFE = 30 * 86400;  // and after this in any case

function SessionCookieName: AnsiString;
begin
  Result := LynEnv('LYN_SESSION_COOKIE', 'lyn_pascal_session');
  if Result = '' then Result := 'lyn_pascal_session';
end;

function UnixNow: Int64;
begin
  Result := DateTimeToUnix(Now, False);
end;

{ What the table has instead of the id: who can read the database can't take over a session }
function StoredId(const Id: AnsiString): AnsiString;
begin
  Result := LynSha256Hex('session' + #0 + Id);
end;

procedure DeleteStored(const Id: AnsiString);
begin
  if Id = '' then Exit;
  if LynDbInstance.IsOpen then
  begin
    OfSessions('DELETE FROM _lyn_sessions WHERE id = ?', [LynStr(StoredId(Id))], False);
  end
  else
  begin
    EnterCriticalSection(GAuthLock);
    try
      GSessMem.Del(StoredId(Id));
    finally
      LeaveCriticalSection(GAuthLock);
    end;
  end;
end;

function LynQuickSignInAllowed(const Req: TLynRequest; const Cfg: TLynConfig; out Why: AnsiString): Boolean;
begin
  if (Cfg.AdminPassword <> '') or (Cfg.AdminPasswordHash <> '') then
  begin
    Why := 'a password is configured';
    Exit(False);
  end;
  Result := LynIsDevVisitor(Req, Cfg, Why);
end;

procedure LynSessionLoad(const Req: TLynRequest);
var
  CookieVal, Sid, Why: AnsiString;
  Row, Parsed: TLynVal;
  Ok: Boolean;
  Seen, T: Int64;
begin
  LynSessionReset;
  GSession.Loaded := True;
  CookieVal := '';
  if Req.Cookies.Kind = lvObj then
    CookieVal := Req.Cookies.GetStr(SessionCookieName, '');
  if (CookieVal = '') or (Length(CookieVal) > 512) then Exit;
  if not LynVerifySignedValue(CookieVal, GLynConfig.AppKey, Sid, 'session') or (Sid = '') then Exit;
  Row := LynNull;
  if LynDbInstance.IsOpen then
  begin
    Row := OfSessions('SELECT data, updated_at FROM _lyn_sessions WHERE id = ?', [LynStr(StoredId(Sid))], True);
  end
  else
  begin
    EnterCriticalSection(GAuthLock);
    try
      if GSessMem.Has(StoredId(Sid)) then Row := GSessMem[StoredId(Sid)].Clone;
    finally
      LeaveCriticalSection(GAuthLock);
    end;
  end;
  // An id that isn't there any more is never used again: whoever signs in gets a new one
  if Row.IsNull then Exit;
  Parsed := LynJsonDecode(Row.GetStr('data', '{}'), Ok);
  if not Ok or (Parsed.Kind <> lvObj) then Exit;
  T := UnixNow;
  Seen := Row.GetInt('updated_at', 0);
  if (Seen + SESSION_IDLE < T) or (Parsed.GetInt('_since', 0) + SESSION_LIFE < T) or
     ((Parsed.GetStr('_by') = 'quick') and not LynQuickSignInAllowed(Req, GLynConfig, Why)) then
  begin
    DeleteStored(Sid);
    Exit;
  end;
  GSession.SessionId := Sid;
  GSession.Data := Parsed;
  GSession.Stored := True;
  // Being used keeps it alive, without writing for every request
  if Seen + 3600 < T then GSession.Dirty := True;
end;

procedure LynSessionSave;
var
  T: Int64;
  UserId, Encoded: AnsiString;
  Imp: TLynVal;
  I: SizeInt;
begin
  if not GSession.Loaded or not GSession.Dirty then Exit;
  GSession.Dirty := False;
  // Nothing to remember: no row and no cookie
  if not GSession.Stored and (GSession.Data.Len = 0) then Exit;
  T := UnixNow;
  if GSession.SessionId = '' then GSession.SessionId := LynRandomHex(32);
  if not GSession.Data.Has('_since') then GSession.Data['_since'] := LynInt(T);
  UserId := '';
  // (while acting as somebody else it is still the session of who does it)
  Imp := GSession.Data['_impersonator'];
  if Imp.Kind <> lvObj then Imp := GSession.Data['_auth_user'];
  if Imp.Kind = lvObj then UserId := Imp.GetStr('id', '');
  Encoded := GSession.Data.ToJson;
  if LynDbInstance.IsOpen then
  begin
    if GSession.Stored then
    begin
      // Ended on another device while this request ran: it stays ended
      if OfSessions('UPDATE _lyn_sessions SET user_id = ?, data = ?, updated_at = ? WHERE id = ?',
        [LynStr(UserId), LynStr(Encoded), LynInt(T), LynStr(StoredId(GSession.SessionId))], False).AsInt = 0 then Exit;
    end
    else
    begin
      OfSessions('DELETE FROM _lyn_sessions WHERE updated_at < ?', [LynInt(T - SESSION_IDLE)], False);
      OfSessions('INSERT INTO _lyn_sessions (id, user_id, data, updated_at) VALUES (?, ?, ?, ?)',
        [LynStr(StoredId(GSession.SessionId)), LynStr(UserId), LynStr(Encoded), LynInt(T)], False);
    end;
  end
  else
  begin
    EnterCriticalSection(GAuthLock);
    try
      if GSession.Stored and not GSessMem.Has(StoredId(GSession.SessionId)) then Exit;
      if not GSession.Stored then
        for I := GSessMem.Len - 1 downto 0 do
          if LynPairAt(GSessMem, I).Val.GetInt('updated_at') < T - SESSION_IDLE then GSessMem.Del(LynPairAt(GSessMem, I).Key);
      GSessMem[StoredId(GSession.SessionId)] := LynObj([LynStr('user_id'), LynStr(UserId), LynStr('data'), LynStr(Encoded), LynStr('updated_at'), LynInt(T)]);
    finally
      LeaveCriticalSection(GAuthLock);
    end;
  end;
  GSession.Stored := True;
  LynSetCookie(SessionCookieName, LynSignValue(GSession.SessionId, GLynConfig.AppKey, 'session'), SESSION_IDLE, True, 'Lax');
end;

procedure LynSessionRegenerate;
begin
  if not GSession.Loaded then LynSessionLoad(GCurrentRequest);
  DeleteStored(GSession.SessionId);
  GSession.SessionId := '';
  GSession.Stored := False;
  GSession.Loaded := True;
  GSession.Dirty := True;
  GSession.UserRead := False;
  GSession.KeysOf := 0;
  GSession.Data.Del('_since');
  LynSessionSave;
end;

procedure LynSessionDestroy;
begin
  if not GSession.Loaded then LynSessionLoad(GCurrentRequest);
  DeleteStored(GSession.SessionId);
  LynSessionReset;
  GSession.Loaded := True;
  LynClearCookie(SessionCookieName);
end;

procedure LynInvalidateUserSessions(const UserId: AnsiString; KeepCurrent: Boolean);
var
  Keep: AnsiString;
  I: SizeInt;
  P: TLynPair;
begin
  if UserId = '' then Exit;
  Keep := '';
  if KeepCurrent and not GSession.Loaded then LynSessionLoad(GCurrentRequest);
  if KeepCurrent and (GSession.SessionId <> '') then Keep := StoredId(GSession.SessionId);
  if LynDbInstance.IsOpen then
  begin
    OfSessions('DELETE FROM _lyn_sessions WHERE user_id = ? AND id <> ?', [LynStr(UserId), LynStr(Keep)], False);
    Exit;
  end;
  EnterCriticalSection(GAuthLock);
  try
    for I := GSessMem.Len - 1 downto 0 do
    begin
      P := LynPairAt(GSessMem, I);
      if (P.Val.GetStr('user_id') = UserId) and (P.Key <> Keep) then GSessMem.Del(P.Key);
    end;
  finally
    LeaveCriticalSection(GAuthLock);
  end;
end;

{ Reads the session of this request, once }
procedure NeedSession;
begin
  if not GSession.Loaded then LynSessionLoad(GCurrentRequest);
end;

function LynSessionUsed: Boolean;
begin
  Result := GSession.Loaded and ((GSession.SessionId <> '') or (GSession.Data.Kind = lvObj) and (GSession.Data.Len > 0));
end;

function LynSessionGet(const Key: AnsiString; const Def: TLynVal): TLynVal;
begin
  NeedSession;
  if (GSession.Data.Kind = lvObj) and GSession.Data.Has(Key) then
    Result := GSession.Data[Key]
  else
    Result := Def;
end;

function LynSessionGet(const Key: AnsiString): TLynVal;
begin
  Result := LynSessionGet(Key, LynNull);
end;

procedure LynSessionSet(const Key: AnsiString; const Val: TLynVal);
begin
  NeedSession;
  if GSession.Data.Kind <> lvObj then GSession.Data := LynObj;
  GSession.Data[Key] := Val;
  GSession.Dirty := True;
end;

procedure LynSessionDelete(const Key: AnsiString);
begin
  NeedSession;
  if (GSession.Data.Kind = lvObj) and GSession.Data.Has(Key) then
  begin
    GSession.Data.Del(Key);
    GSession.Dirty := True;
  end;
end;

{ Auth }

procedure LynAuthProvider(Fn: TLynUserFn);
begin
  GProvider := Fn;
end;

{ What comes back from a sign-in must never contain the password's hash }
function WithoutSecrets(const User: TLynVal): TLynVal;
var
  I: SizeInt;
  Low: AnsiString;
begin
  if User.Kind <> lvObj then Exit(User);
  Result := User.Clone;
  for I := Result.Len - 1 downto 0 do
  begin
    Low := LowerCase(LynPairAt(Result, I).Key);
    if (Low = 'password') or (Low = 'password_hash') or (Low = 'passwordhash') or (Low = 'pass_hash') or (Low = 'remember_token') or (Low = 'totp_secret') then
      Result.Del(LynPairAt(Result, I).Key);
  end;
end;

procedure LynAuthLogin(const User: TLynVal);
begin
  if (User.Kind <> lvObj) or (User.GetStr('id') = '') then raise Exception.Create('LynAuthLogin needs an account with an id');
  NeedSession;
  // Nothing of the visitor before counts for the account, and the id is a new one
  GSession.Data := LynObj;
  LynSessionSet('_auth_user', WithoutSecrets(User));
  LynSessionRegenerate;
end;

procedure LynAuthLogout;
begin
  LynSessionDestroy;
end;

function LynAuthHasProvider: Boolean;
begin
  Result := Assigned(GProvider);
end;

function LynAuthUser: TLynVal;
begin
  Result := LynSessionGet('_auth_user', LynNull);
  if (Result.Kind <> lvObj) or not Assigned(GProvider) then Exit;
  if not GSession.UserRead then
  begin
    GSession.UserRead := True;
    GSession.User := LynNull;
    GSession.User := WithoutSecrets(GProvider(Result['id']));
  end;
  Result := GSession.User;
end;

function LynAuthId: TLynVal;
var
  U: TLynVal;
begin
  U := LynAuthUser;
  if U.Kind = lvObj then Result := U['id']
  else Result := LynNull;
end;

function LynAuthCheck: Boolean;
begin
  Result := not LynAuthUser.IsNull;
end;

function LynAuthQuick(const Req: TLynRequest; const Cfg: TLynConfig; const User: TLynVal; out Why: AnsiString): Boolean;
begin
  Result := LynQuickSignInAllowed(Req, Cfg, Why);
  if not Result then Exit;
  LynAuthImpersonate(User);
  // The mark ends the session as soon as it is used from elsewhere, or a password is configured (LynSessionLoad)
  LynSessionSet('_by', LynStr('quick'));
  LynSessionSave;
end;

function LynAuthDemoAllowed: Boolean;
var
  Why: AnsiString;
begin
  Result := LynQuickSignInAllowed(GCurrentRequest, GLynConfig, Why);
end;

function LynAuthDemo(const User: TLynVal): Boolean;
begin
  Result := LynAuthDemoAllowed;
  if not Result then Exit;
  LynAuthLogin(User);
  LynSessionSet('_by', LynStr('quick'));
  LynSessionSave;
end;

function LynDemoPassword(const Known: AnsiString): AnsiString;
begin
  Result := Known;
  if LynConfigIsProd(GLynConfig) then Result := LynEnv('DEMO_PASSWORD', LynRandomHex(16));
end;

procedure LynAuthImpersonate(const TargetUser: TLynVal);
begin
  if (TargetUser.Kind <> lvObj) or (TargetUser.GetStr('id') = '') then raise Exception.Create('LynAuthImpersonate needs an account with an id');
  if LynAuthCheck and not LynAuthIsImpersonating then
    LynSessionSet('_impersonator', GSession.Data['_auth_user']);
  LynSessionSet('_impersonating', LynBool(True));
  LynSessionSet('_auth_user', WithoutSecrets(TargetUser));
  LynSessionRegenerate;
end;

procedure LynAuthStopImpersonating;
var
  Orig: TLynVal;
begin
  if not LynAuthIsImpersonating then Exit;
  Orig := LynSessionGet('_impersonator', LynNull);
  // Nobody was signed in before
  if Orig.IsNull then
  begin
    LynAuthLogout;
    Exit;
  end;
  LynSessionSet('_auth_user', Orig);
  LynSessionDelete('_impersonator');
  LynSessionDelete('_impersonating');
  LynSessionRegenerate;
end;

function LynAuthIsImpersonating: Boolean;
begin
  Result := LynSessionGet('_impersonating', LynNull).AsBool or not LynSessionGet('_impersonator', LynNull).IsNull;
end;

function LynAuthImpersonatorId: TLynVal;
var
  Imp: TLynVal;
begin
  Imp := LynSessionGet('_impersonator', LynNull);
  if Imp.Kind = lvObj then Result := Imp['id']
  else Result := LynNull;
end;

function LynAccountsTable: AnsiString;
var
  Name: AnsiString;
begin
  Result := '';
  if not LynDbInstance.IsOpen then Exit;
  for Name in LynDbInstance.TableNames do
    if (LowerCase(Name) = 'users') or (LowerCase(Name) = 'members') or (LowerCase(Name) = 'staff') then Exit(Name);
end;

function AsAccount(const Row: TLynVal): TLynVal;
begin
  Result := LynObj([
    LynStr('id'), Row['id'],
    LynStr('name'), LynCoalesce(Row['name'], LynCoalesce(Row['full_name'], LynCoalesce(Row['display_name'], Row['email']))),
    LynStr('email'), LynCoalesce(Row['email'], Row['username']),
    LynStr('role'), LynCoalesce(Row['role'], LynStr('member'))
  ]);
end;

function LynAuthListAccounts(Limit: Integer): TLynVal;
var
  Tbl: AnsiString;
  Rows: TLynVal;
  I: SizeInt;
begin
  Result := LynArr;
  Tbl := LynAccountsTable;
  if Tbl = '' then Exit;
  Rows := LynDbInstance.Query('SELECT * FROM ' + LynQuoteIdent(Tbl) + ' ORDER BY id LIMIT ?', [LynInt(Limit)]);
  for I := 0 to Rows.Len - 1 do Result.Push(AsAccount(Rows.At[I]));
end;

function LynAuthFindAccount(const Id: AnsiString): TLynVal;
var
  Tbl: AnsiString;
  Known: Boolean;
begin
  Result := LynNull;
  Tbl := LynAccountsTable;
  if (Tbl = '') or (Id = '') then Exit;
  Result := LynDbInstance.QueryOne('SELECT * FROM ' + LynQuoteIdent(Tbl) + ' WHERE CAST(id AS TEXT) = ? LIMIT 1', [LynStr(Id)]);
  if Result.IsNull then Exit;
  Known := Result.Has('role');
  Result := AsAccount(Result);
  if not Known then Result['role'] := LynNull;
end;

{ Granular RBAC & Gates }

var
  GPermChange: LongInt = 1;     // grows with every change of what somebody may do
  GRbacDb: TLynDb = nil;        // where the tables of Access Control are known to be
  GRbacPath: AnsiString = '';

procedure PermsChanged;
begin
  InterlockedIncrement(GPermChange);
end;

{ Reading makes no tables: without them Lyn Admin has given nobody anything }
function RbacTables: Boolean;
begin
  if not LynDbInstance.IsOpen then Exit(False);
  if (GRbacDb = LynDbInstance) and (GRbacPath = LynDbInstance.Path) then Exit(True);
  Result := LynDbInstance.HasTable('_lyn_roles') and LynDbInstance.HasTable('_lyn_user_groups') and LynDbInstance.HasTable('_lyn_permissions');
  if not Result or (LynDbInstance.Path = '') then Exit;
  GRbacPath := LynDbInstance.Path;
  GRbacDb := LynDbInstance;
end;

procedure LynPermRegister(const Key, LabelText, GroupName: AnsiString);
var
  I, N: SizeInt;
begin
  EnterCriticalSection(GAuthLock);
  try
    for I := 0 to High(GPermDefs) do
      if GPermDefs[I].Key = Key then
      begin
        if LabelText <> '' then GPermDefs[I].LabelText := LabelText;
        if GroupName <> '' then GPermDefs[I].GroupName := GroupName;
        Exit;
      end;
    N := Length(GPermDefs);
    SetLength(GPermDefs, N + 1);
    GPermDefs[N].Key := Key;
    GPermDefs[N].LabelText := LabelText;
    GPermDefs[N].GroupName := GroupName;
  finally
    LeaveCriticalSection(GAuthLock);
  end;
end;

procedure AddUniqueStr(var Container: TLynVal; const Bucket, Key: AnsiString);
var
  Arr: TLynVal;
  I: SizeInt;
begin
  if Container.Kind <> lvObj then Container := LynObj;
  if Container.Has(Bucket) then Arr := Container[Bucket] else Arr := LynArr;
  for I := 0 to Arr.Len - 1 do
    if Arr.At[I].AsStr = Key then Exit;
  Arr.Push(LynStr(Key));
  Container[Bucket] := Arr;
end;

procedure LynPermGrantRole(const Role, PermKey: AnsiString);
begin
  EnterCriticalSection(GAuthLock);
  try
    AddUniqueStr(GRolePerms, LowerCase(Role), PermKey);
    PermsChanged;
  finally
    LeaveCriticalSection(GAuthLock);
  end;
end;

function SlugifyStr(const S: AnsiString): AnsiString; forward;

procedure LynPermRevokeRole(const Role, PermKey: AnsiString);
var
  R: AnsiString;
  OldArr, NewArr: TLynVal;
  I: SizeInt;
begin
  R := LowerCase(Role);
  PermsChanged;
  EnterCriticalSection(GAuthLock);
  try
    if (GRolePerms.Kind = lvObj) and GRolePerms.Has(R) then
    begin
      OldArr := GRolePerms[R];
      NewArr := LynArr;
      for I := 0 to OldArr.Len - 1 do
        if OldArr.At[I].AsStr <> PermKey then NewArr.Push(OldArr.At[I]);
      GRolePerms[R] := NewArr;
    end;
  finally
    LeaveCriticalSection(GAuthLock);
  end;
  // The same role may have it from Lyn Admin
  if not RbacTables then Exit;
  OldArr := LynDbInstance.QueryOne('SELECT permissions_json FROM _lyn_roles WHERE slug = ?', [LynStr(SlugifyStr(R))]);
  if OldArr.Kind <> lvObj then Exit;
  OldArr := LynJsonDecode(OldArr.GetStr('permissions_json'));
  NewArr := LynArr;
  for I := 0 to OldArr.Len - 1 do
    if OldArr.At[I].AsStr <> PermKey then NewArr.Push(OldArr.At[I]);
  if NewArr.Len <> OldArr.Len then
    LynDbInstance.Exec('UPDATE _lyn_roles SET permissions_json = ? WHERE slug = ?', [LynStr(NewArr.ToJson), LynStr(SlugifyStr(R))]);
end;

procedure LynPermGrantUser(const UserId, PermKey: AnsiString);
begin
  EnterCriticalSection(GAuthLock);
  try
    AddUniqueStr(GUserPerms, UserId, PermKey);
    PermsChanged;
  finally
    LeaveCriticalSection(GAuthLock);
  end;
end;


{ Ids are compared as texts: 7 and "7" are the same, "7x" is another one }
function HasId(const List: TLynVal; const Id: AnsiString): Boolean;
var
  I: SizeInt;
begin
  Result := False;
  if List.Kind = lvArr then
    for I := 0 to List.Len - 1 do
      if List.At[I].AsStr = Id then Exit(True);
end;

function LynPermUserKeys(const User: TLynVal): TLynVal;
var
  Role, Uid: AnsiString;
  Arr: TLynVal;
  I: SizeInt;
  procedure AppendFrom(const A: TLynVal);
  var
    J, K: SizeInt;
    Key: AnsiString;
    Found: Boolean;
  begin
    if A.Kind <> lvArr then Exit;
    for J := 0 to A.Len - 1 do
    begin
      Key := A.At[J].AsStr;
      Found := False;
      for K := 0 to Result.Len - 1 do
        if Result.At[K].AsStr = Key then begin Found := True; Break; end;
      if not Found then Result.Push(LynStr(Key));
    end;
  end;
begin
  Result := LynArr;
  if User.Kind <> lvObj then Exit;
  Role := LowerCase(User.GetStr('role', ''));
  Uid := User.GetStr('id', '');
  if Role = 'admin' then Result.Push(LynStr('*'));
  EnterCriticalSection(GAuthLock);
  try
    if (GRolePerms.Kind = lvObj) and GRolePerms.Has(Role) then
      AppendFrom(GRolePerms[Role]);
    if (GUserPerms.Kind = lvObj) and (Uid <> '') and GUserPerms.Has(Uid) then
      AppendFrom(GUserPerms[Uid]);
  finally
    LeaveCriticalSection(GAuthLock);
  end;
  if User.Has('permissions') then
  begin
    Arr := User['permissions'];
    AppendFrom(Arr);
  end;
  // Also merge persistent SQLite RBAC role & user-group grants edited via Admin Console
  if LynDbInstance.IsOpen then
  begin
    try
      if not RbacTables then Exit;
      if Role = '' then Arr := LynArr
      else Arr := LynDbInstance.Query('SELECT permissions_json FROM _lyn_roles WHERE slug = ?', [LynStr(SlugifyStr(Role))]);
      for I := 0 to Arr.Len - 1 do
        AppendFrom(LynJsonDecode(Arr.At[I].GetStr('permissions_json', '[]')));
      if Uid <> '' then
      begin
        Arr := LynPermListGroups;
        for I := 0 to Arr.Len - 1 do
          if HasId(Arr.At[I]['memberIds'], Uid) then
            AppendFrom(Arr.At[I]['effectivePermissions']);
      end;
    except
      // (fewer permissions, never more)
      on E: Exception do WriteLn(StdErr, 'The roles in the database can''t be read: ', E.Message);
    end;
  end;
end;

function SlugifyStr(const S: AnsiString): AnsiString;
var
  I: SizeInt;
  C: Char;
begin
  Result := '';
  for I := 1 to Length(S) do
  begin
    C := LowerCase(S[I]);
    if C in ['a'..'z', '0'..'9'] then Result := Result + C
    else if (Length(Result) > 0) and (Result[Length(Result)] <> '-') then Result := Result + '-';
  end;
  Result := TrimSet(Result, ['-']);
  if Result = '' then Result := 'item';
end;

procedure LynPermEnsureTables;
begin
  if not LynDbInstance.IsOpen then LynThrow(422, 'Roles and groups need a database');
  if RbacTables then Exit;
  LynDbInstance.Exec(
    'CREATE TABLE IF NOT EXISTS _lyn_permissions (' +
    'perm_key TEXT PRIMARY KEY, ' +
    'label TEXT NOT NULL DEFAULT '''', ' +
    'category TEXT NOT NULL DEFAULT ''Custom'', ' +
    'description TEXT NOT NULL DEFAULT '''', ' +
    'created_at TEXT NOT NULL DEFAULT (datetime(''now'')))');
  LynDbInstance.Exec(
    'CREATE TABLE IF NOT EXISTS _lyn_roles (' +
    'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'name TEXT NOT NULL, ' +
    'slug TEXT NOT NULL UNIQUE, ' +
    'description TEXT NOT NULL DEFAULT '''', ' +
    'permissions_json TEXT NOT NULL DEFAULT ''[]'', ' +
    'created_at TEXT NOT NULL DEFAULT (datetime(''now'')))');
  LynDbInstance.Exec(
    'CREATE TABLE IF NOT EXISTS _lyn_user_groups (' +
    'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'name TEXT NOT NULL, ' +
    'slug TEXT NOT NULL UNIQUE, ' +
    'description TEXT NOT NULL DEFAULT '''', ' +
    'role_ids_json TEXT NOT NULL DEFAULT ''[]'', ' +
    'member_ids_json TEXT NOT NULL DEFAULT ''[]'', ' +
    'created_at TEXT NOT NULL DEFAULT (datetime(''now'')))');
end;

{ tasks.edit_all -> 'Tasks', 'Edit All' }
procedure PermWords(const Key: AnsiString; out Area, Rest: AnsiString);
var
  P, I: SizeInt;

  function Title(const S: AnsiString): AnsiString;
  var
    N: SizeInt;
  begin
    Result := Trim(StringsReplace(S, ['_', '-', '.', ':', '/'], [' ', ' ', ' ', ' ', ' '], [rfReplaceAll]));
    for N := 1 to Length(Result) do
      if (N = 1) or (Result[N - 1] = ' ') then Result[N] := UpCase(Result[N]);
  end;

begin
  P := 0;
  for I := 1 to Length(Key) do
    if Key[I] in ['.', ':', '/'] then begin P := I; Break; end;
  if P = 0 then P := Length(Key) + 1;
  Area := Title(Copy(Key, 1, P - 1));
  Rest := Title(Copy(Key, P + 1, Length(Key)));
end;

function PermShown(const Key, LabelText, Category, Desc: AnsiString; Custom: Boolean): TLynVal;
var
  L, C, Area, Rest: AnsiString;
begin
  PermWords(Key, Area, Rest);
  L := LabelText;
  C := Category;
  // (named after itself: nobody gave it a name)
  if (L = '') or (L = Key) then L := Area + StrUtils.IfThen(Rest <> '', ' — ' + Rest);
  if (C = '') or (C = 'App') and ((LabelText = '') or (LabelText = Key)) then C := Area;
  Result := LynObj([LynStr('key'), LynStr(Key), LynStr('label'), LynStr(L),
    LynStr('category'), LynStr(C), LynStr('description'), LynStr(Desc), LynStr('isCustom'), LynBool(Custom), LynStr('sources'), LynArr]);
  if Custom then Result['sources'] := LynArr([LynObj([LynStr('kind'), LynStr('custom')])]);
end;

function LynPermDiscoverAll: TLynVal;
var
  I, J: SizeInt;
  Rows, Row: TLynVal;
  Known: Boolean;
begin
  Result := LynArr;
  EnterCriticalSection(GAuthLock);
  try
    for I := 0 to High(GPermDefs) do
      Result.Push(PermShown(GPermDefs[I].Key, GPermDefs[I].LabelText, StrUtils.IfThen(GPermDefs[I].GroupName = '', 'App', GPermDefs[I].GroupName), '', False));
  finally
    LeaveCriticalSection(GAuthLock);
  end;
  if not RbacTables then Exit;
  Rows := LynDbInstance.Query('SELECT perm_key, label, category, description FROM _lyn_permissions ORDER BY perm_key', []);
  for I := 0 to Rows.Len - 1 do
  begin
    Row := Rows.At[I];
    Known := False;
    for J := 0 to Result.Len - 1 do Known := Known or (Result.At[J].GetStr('key') = Row.GetStr('perm_key'));
    if not Known then Result.Push(PermShown(Row.GetStr('perm_key'), Row.GetStr('label'), Row.GetStr('category'), Row.GetStr('description'), True));
  end;
end;

{ Letters, digits and _ - . : / with * at the end: what can be written in code }
function IsPermKey(const Key: AnsiString): Boolean;
var
  I: SizeInt;
begin
  Result := (Key <> '') and (Length(Key) <= 120);
  for I := 1 to Length(Key) do
    if not (Key[I] in ['a'..'z', 'A'..'Z', '0'..'9', '_', '-', '.', ':', '/']) and not ((Key[I] = '*') and (I = Length(Key)) and ((I = 1) or (Key[I - 1] = '.'))) then Exit(False);
end;

function LynPermSaveCustom(const Key, LabelText, Category, Desc: AnsiString): TLynVal;
var
  K, L, C: AnsiString;
begin
  K := LowerCase(Trim(Key));
  if not IsPermKey(K) or (Pos('*', K) > 0) or not (K[1] in ['a'..'z', '0'..'9']) then LynThrow(422, 'A permission key has letters, digits and . _ - : / only, for example tasks.delete');
  L := Trim(LabelText);
  C := Trim(Category);
  if C = '' then C := 'Custom';
  LynPermEnsureTables;
  LynDbInstance.Exec(
    'INSERT INTO _lyn_permissions (perm_key, label, category, description) VALUES (?, ?, ?, ?) ' +
    'ON CONFLICT(perm_key) DO UPDATE SET label = excluded.label, category = excluded.category, description = excluded.description',
    [LynStr(K), LynStr(L), LynStr(C), LynStr(Trim(Desc))]);
  PermsChanged;
  Result := PermShown(K, L, C, Trim(Desc), True);
end;

function LynPermDeleteCustom(const Key: AnsiString): Boolean;
begin
  if not RbacTables then Exit(False);
  Result := LynDbInstance.Exec('DELETE FROM _lyn_permissions WHERE perm_key = ? OR perm_key = LOWER(?)', [LynStr(Trim(Key)), LynStr(Trim(Key))]) > 0;
  PermsChanged;
end;

{ The list in a column; what isn't one is empty }
function ListIn(const Row: TLynVal; const Column: AnsiString): TLynVal;
begin
  Result := LynJsonDecode(Row.GetStr(Column, '[]'));
  if Result.Kind <> lvArr then Result := LynArr;
end;

function LynPermListRoles: TLynVal;
var
  Rows, Row, Perms, Groups, GroupIds: TLynVal;
  I, J: SizeInt;
begin
  // (what the code grants is not copied here: a grant that is taken out of the code is gone)
  Result := LynArr;
  if not RbacTables then Exit;
  Rows := LynDbInstance.Query('SELECT id, name, slug, description, permissions_json FROM _lyn_roles ORDER BY id', []);
  Groups := LynDbInstance.Query('SELECT id, role_ids_json FROM _lyn_user_groups ORDER BY id', []);
  for I := 0 to Rows.Len - 1 do
  begin
    Row := Rows.At[I];
    Perms := ListIn(Row, 'permissions_json');
    GroupIds := LynArr;
    for J := 0 to Groups.Len - 1 do
      if HasId(ListIn(Groups.At[J], 'role_ids_json'), Row.GetStr('id')) then GroupIds.Push(Groups.At[J]['id']);
    Result.Push(LynObj([
      LynStr('id'), Row['id'], LynStr('slug'), Row['slug'], LynStr('name'), Row['name'], LynStr('description'), Row['description'],
      LynStr('isSystem'), LynBool(False), LynStr('permissions'), Perms, LynStr('permissionCount'), LynInt(Perms.Len),
      LynStr('groupIds'), GroupIds, LynStr('groupCount'), LynInt(GroupIds.Len)
    ]));
  end;
end;

{ The one with this id in a list of rows, or LynNull }
function ById(const List: TLynVal; const Id: AnsiString): TLynVal;
var
  I: SizeInt;
begin
  Result := LynNull;
  for I := 0 to List.Len - 1 do
    if List.At[I].GetStr('id') = Id then Exit(List.At[I]);
end;

{ A slug that no other row of the table has; one that was asked for and is taken is refused }
function FreeSlug(const Table, Name, Asked, OwnId: AnsiString): AnsiString;
var
  N: Integer;
  Base: AnsiString;
begin
  Base := SlugifyStr(StrUtils.IfThen(Trim(Asked) <> '', Asked, Name));
  Result := Base;
  N := 1;
  while not LynDbInstance.QueryOne('SELECT id FROM ' + Table + ' WHERE slug = ? AND CAST(id AS TEXT) <> ?', [LynStr(Result), LynStr(OwnId)]).IsNull do
  begin
    if Trim(Asked) <> '' then LynThrow(422, 'The slug "' + Result + '" is taken');
    // (another name may give the same slug, the same name may not)
    if not LynDbInstance.QueryOne('SELECT id FROM ' + Table + ' WHERE LOWER(name) = LOWER(?) AND CAST(id AS TEXT) <> ?', [LynStr(Trim(Name)), LynStr(OwnId)]).IsNull then
      LynThrow(422, 'There is one with this name already');
    Inc(N);
    Result := Base + '-' + IntToStr(N);
  end;
end;

function LynPermSaveRole(const Id: TLynVal; const Name, Slug, Desc: AnsiString; const Perms: TLynVal): TLynVal;
var
  Own, S, NewId: AnsiString;
  Kept, Next: TLynVal;
  I, J: SizeInt;
begin
  if Trim(Name) = '' then LynThrow(422, 'Role name is required');
  Kept := LynArr;
  if Perms.Kind = lvArr then
    for I := 0 to Perms.Len - 1 do
    begin
      if not IsPermKey(Trim(Perms.At[I].AsStr)) then LynThrow(422, '"' + Copy(Perms.At[I].AsStr, 1, 100) + '" isn''t a permission key');
      S := LowerCase(Trim(Perms.At[I].AsStr));
      // (in the order of the alphabet)
      if not HasId(Kept, S) then
      begin
        Next := LynArr;
        for J := 0 to Kept.Len - 1 do
          if Kept.At[J].AsStr < S then Next.Push(Kept.At[J]);
        Next.Push(LynStr(S));
        for J := 0 to Kept.Len - 1 do
          if Kept.At[J].AsStr > S then Next.Push(Kept.At[J]);
        Kept := Next;
      end;
    end;
  LynPermEnsureTables;
  Own := Id.AsStr;
  LynDbInstance.BeginTx;
  try
    if (Own <> '') and ById(LynPermListRoles, Own).IsNull then LynThrow(422, 'Role #' + Copy(Own, 1, 50) + ' not found.');
    S := FreeSlug('_lyn_roles', Name, Slug, Own);
    if Own <> '' then
    begin
      LynDbInstance.Exec('UPDATE _lyn_roles SET name = ?, slug = ?, description = ?, permissions_json = ? WHERE CAST(id AS TEXT) = ?',
        [LynStr(Trim(Name)), LynStr(S), LynStr(Trim(Desc)), LynStr(Kept.ToJson), LynStr(Own)]);
      NewId := Own;
    end
    else
      NewId := IntToStr(LynDbInstance.InsertExec('INSERT INTO _lyn_roles (name, slug, description, permissions_json) VALUES (?, ?, ?, ?)',
        [LynStr(Trim(Name)), LynStr(S), LynStr(Trim(Desc)), LynStr(Kept.ToJson)]));
    LynDbInstance.CommitTx;
  except
    LynDbInstance.RollbackTx;
    raise;
  end;
  PermsChanged;
  Result := ById(LynPermListRoles, NewId);
end;

function LynPermDeleteRole(const Id: TLynVal): Boolean;
begin
  if not RbacTables then Exit(False);
  Result := LynDbInstance.Exec('DELETE FROM _lyn_roles WHERE CAST(id AS TEXT) = ?', [LynStr(Id.AsStr)]) > 0;
  PermsChanged;
end;

function LynPermListGroups: TLynVal;
var
  Rows, Roles, Row, Asked, RoleIds, Members, Eff, Mine, Role: TLynVal;
  I, J, K: SizeInt;
begin
  Result := LynArr;
  if not RbacTables then Exit;
  Rows := LynDbInstance.Query('SELECT id, name, slug, description, role_ids_json, member_ids_json FROM _lyn_user_groups ORDER BY id', []);
  if Rows.Len = 0 then Exit;
  Roles := LynPermListRoles;
  for I := 0 to Rows.Len - 1 do
  begin
    Row := Rows.At[I];
    Asked := ListIn(Row, 'role_ids_json');
    Members := ListIn(Row, 'member_ids_json');
    RoleIds := LynArr;
    Eff := LynArr;
    Mine := LynArr;
    for J := 0 to Asked.Len - 1 do
    begin
      // A role that is gone gives nobody anything
      Role := ById(Roles, Asked.At[J].AsStr);
      if Role.IsNull then Continue;
      RoleIds.Push(Role['id']);
      Mine.Push(LynObj([LynStr('id'), Role['id'], LynStr('slug'), Role['slug'], LynStr('name'), Role['name'], LynStr('permissionCount'), Role['permissionCount']]));
      for K := 0 to Role['permissions'].Len - 1 do
        if not HasId(Eff, Role['permissions'].At[K].AsStr) then Eff.Push(Role['permissions'].At[K]);
    end;
    Result.Push(LynObj([
      LynStr('id'), Row['id'], LynStr('slug'), Row['slug'], LynStr('name'), Row['name'], LynStr('description'), Row['description'],
      LynStr('roleIds'), RoleIds, LynStr('roles'), Mine, LynStr('memberIds'), Members, LynStr('memberCount'), LynInt(Members.Len),
      LynStr('effectivePermissions'), Eff
    ]));
  end;
end;

function LynPermSaveGroup(const Id: TLynVal; const Name, Slug, Desc: AnsiString; const RoleIds, MemberIds: TLynVal): TLynVal;
var
  Own, S, NewId: AnsiString;
  Roles, Role, Kept, Members: TLynVal;
  I: SizeInt;
begin
  if Trim(Name) = '' then LynThrow(422, 'Group name is required');
  Members := LynArr;
  if MemberIds.Kind = lvArr then
    for I := 0 to MemberIds.Len - 1 do
      if (MemberIds.At[I].AsStr <> '') and not HasId(Members, MemberIds.At[I].AsStr) then Members.Push(MemberIds.At[I]);
  LynPermEnsureTables;
  Own := Id.AsStr;
  LynDbInstance.BeginTx;
  try
    if (Own <> '') and LynDbInstance.QueryOne('SELECT id FROM _lyn_user_groups WHERE CAST(id AS TEXT) = ?', [LynStr(Own)]).IsNull then
      LynThrow(422, 'User group #' + Copy(Own, 1, 50) + ' not found.');
    Roles := LynPermListRoles;
    Kept := LynArr;
    if RoleIds.Kind = lvArr then
      for I := 0 to RoleIds.Len - 1 do
      begin
        Role := ById(Roles, RoleIds.At[I].AsStr);
        if Role.IsNull then LynThrow(422, 'Role #' + Copy(RoleIds.At[I].AsStr, 1, 50) + ' not found.');
        if not HasId(Kept, Role.GetStr('id')) then Kept.Push(Role['id']);
      end;
    S := FreeSlug('_lyn_user_groups', Name, Slug, Own);
    if Own <> '' then
    begin
      LynDbInstance.Exec('UPDATE _lyn_user_groups SET name = ?, slug = ?, description = ?, role_ids_json = ?, member_ids_json = ? WHERE CAST(id AS TEXT) = ?',
        [LynStr(Trim(Name)), LynStr(S), LynStr(Trim(Desc)), LynStr(Kept.ToJson), LynStr(Members.ToJson), LynStr(Own)]);
      NewId := Own;
    end
    else
      NewId := IntToStr(LynDbInstance.InsertExec('INSERT INTO _lyn_user_groups (name, slug, description, role_ids_json, member_ids_json) VALUES (?, ?, ?, ?, ?)',
        [LynStr(Trim(Name)), LynStr(S), LynStr(Trim(Desc)), LynStr(Kept.ToJson), LynStr(Members.ToJson)]));
    LynDbInstance.CommitTx;
  except
    LynDbInstance.RollbackTx;
    raise;
  end;
  PermsChanged;
  Result := ById(LynPermListGroups, NewId);
end;

function LynPermDeleteGroup(const Id: TLynVal): Boolean;
begin
  if not RbacTables then Exit(False);
  Result := LynDbInstance.Exec('DELETE FROM _lyn_user_groups WHERE CAST(id AS TEXT) = ?', [LynStr(Id.AsStr)]) > 0;
  PermsChanged;
end;

function LynPermInspectUser(const UserId: AnsiString): TLynVal;
var
  U, Groups, Mine, Roles, All, Role: TLynVal;
  I, J: SizeInt;

  procedure FromRole(const R: TLynVal; const Source: AnsiString);
  var
    One: TLynVal;
  begin
    One := ById(Roles, R.GetStr('id'));
    if not One.IsNull then One['sources'].Push(LynStr(Source))
    else Roles.Push(LynObj([LynStr('id'), R['id'], LynStr('slug'), R['slug'], LynStr('name'), R['name'], LynStr('sources'), LynArr([LynStr(Source)]), LynStr('permissions'), R['permissions']]));
  end;

begin
  U := LynAuthFindAccount(UserId);
  if U.IsNull then Exit(LynNull);
  All := LynPermListRoles;
  Roles := LynArr;
  for I := 0 to All.Len - 1 do
    if (U.GetStr('role') <> '') and (All.At[I].GetStr('slug') = SlugifyStr(U.GetStr('role'))) then FromRole(All.At[I], 'direct assignment');
  Groups := LynPermListGroups;
  Mine := LynArr;
  for I := 0 to Groups.Len - 1 do
    if HasId(Groups.At[I]['memberIds'], UserId) then
    begin
      Mine.Push(LynObj([LynStr('id'), Groups.At[I]['id'], LynStr('slug'), Groups.At[I]['slug'], LynStr('name'), Groups.At[I]['name']]));
      for J := 0 to Groups.At[I]['roleIds'].Len - 1 do
      begin
        Role := ById(All, Groups.At[I]['roleIds'].At[J].AsStr);
        if not Role.IsNull then FromRole(Role, 'group: ' + Groups.At[I].GetStr('name'));
      end;
    end;
  Result := LynObj([LynStr('user'), U, LynStr('groups'), Mine, LynStr('roles'), Roles, LynStr('permissions'), LynPermUserKeys(U)]);
end;

{ Grant: '*', 'tasks.*' or 'tasks.edit' }
function GrantCovers(const Grant, Key: AnsiString): Boolean;
begin
  Result := (Grant = '*') or (Grant = Key) or
    ((Length(Grant) > 2) and (Copy(Grant, Length(Grant) - 1, 2) = '.*') and (Copy(Key, 1, Length(Grant) - 1) = Copy(Grant, 1, Length(Grant) - 1)));
end;

function LynPermCovers(const Keys: TLynVal; const Key: AnsiString): Boolean;
var
  I: SizeInt;
  One: AnsiString;
begin
  Result := False;
  // 'a|b' or 'a,b': one of them is enough
  for One in SplitString(StringReplace(Key, '|', ',', [rfReplaceAll]), ',') do
    for I := 0 to Keys.Len - 1 do
      if (Trim(One) <> '') and GrantCovers(LowerCase(Keys.At[I].AsStr), LowerCase(Trim(One))) then Exit(True);
end;

function is_allowed(const PermKey: AnsiString): Boolean;
var
  U: TLynVal;
begin
  Result := False;
  U := LynAuthUser;
  if U.IsNull then Exit; // a guest has no permissions
  if GSession.KeysOf <> GPermChange then
  begin
    GSession.KeysOf := GPermChange;
    GSession.Keys := LynPermUserKeys(U);
  end;
  Result := LynPermCovers(GSession.Keys, PermKey);
end;

function isAllowed(const PermKey: AnsiString): Boolean;
begin
  Result := is_allowed(PermKey);
end;

function can(const PermKey: AnsiString): Boolean;
begin
  Result := is_allowed(PermKey);
end;

procedure LynGateDefine(const Ability: AnsiString; Fn: TLynGateFunc);
var
  I, N: SizeInt;
begin
  EnterCriticalSection(GAuthLock);
  try
    for I := 0 to High(GGates) do
      if GGates[I].Name = Ability then begin GGates[I].Fn := Fn; Exit; end;
    N := Length(GGates);
    SetLength(GGates, N + 1);
    GGates[N].Name := Ability;
    GGates[N].Fn := Fn;
  finally
    LeaveCriticalSection(GAuthLock);
  end;
end;

function LynGateAllows(const Ability: AnsiString; const Resource: TLynVal): Boolean;
var
  I: SizeInt;
  Fn: TLynGateFunc;
begin
  Fn := nil;
  EnterCriticalSection(GAuthLock);
  try
    for I := 0 to High(GGates) do
      if GGates[I].Name = Ability then begin Fn := GGates[I].Fn; Break; end;
  finally
    LeaveCriticalSection(GAuthLock);
  end;
  if not Assigned(Fn) then Exit(False); // Fail-closed
  Result := Fn(LynAuthUser, Resource);
end;

procedure LynAuthorize(const Ability: AnsiString; const Resource: TLynVal);
begin
  if not LynGateAllows(Ability, Resource) then
    raise ELynRpcError.Create(403, 'Forbidden: ' + Ability);
end;

{ Sliding-Window Rate Limiter }

const
  MAX_BUCKETS = 50000;

{ When there are too many: the ones that are over, and if that isn't enough the oldest half }
procedure PruneBuckets(T: QWord);
var
  I: SizeInt;
begin
  for I := GRateBuckets.Count - 1 downto 0 do
    if TRateBucket(GRateBuckets[I]).Until_ <= T then GRateBuckets.Delete(I);
  if GRateBuckets.Count >= MAX_BUCKETS then
    for I := GRateBuckets.Count div 2 downto 0 do GRateBuckets.Delete(I);
  GRateBuckets.Pack;
end;

function LynRateLimitAllow(const BucketKey: AnsiString; MaxHits, WindowSec: Integer; out RetryAfter: Integer): Boolean;
var
  T, Window: QWord;
  Key: ShortString;
  J, Keep: SizeInt;
  B: TRateBucket;
begin
  RetryAfter := 0;
  if MaxHits <= 0 then Exit(True);
  if WindowSec <= 0 then WindowSec := 60;
  Window := QWord(WindowSec) * 1000;
  T := GetTickCount64;
  Key := BucketKey;
  if Length(BucketKey) > 100 then Key := LynSha256Hex(BucketKey);
  EnterCriticalSection(GAuthLock);
  try
    B := TRateBucket(GRateBuckets.Find(Key));
    if B = nil then
    begin
      if GRateBuckets.Count >= MAX_BUCKETS then PruneBuckets(T);
      B := TRateBucket.Create;
      GRateBuckets.Add(Key, B);
    end;
    Keep := 0;
    for J := 0 to High(B.Hits) do
      if B.Hits[J] + Window > T then
      begin
        B.Hits[Keep] := B.Hits[J];
        Inc(Keep);
      end;
    SetLength(B.Hits, Keep);
    if Keep >= MaxHits then
    begin
      RetryAfter := Max(1, (B.Hits[0] + Window - T + 999) div 1000);
      Exit(False);
    end;
    SetLength(B.Hits, Keep + 1);
    B.Hits[Keep] := T;
    B.Until_ := T + Window;
    Result := True;
  finally
    LeaveCriticalSection(GAuthLock);
  end;
end;

procedure LynRateLimitClear;
begin
  EnterCriticalSection(GAuthLock);
  try
    GRateBuckets.Clear;
  finally
    LeaveCriticalSection(GAuthLock);
  end;
end;

{ Validation }

{ Characters, not bytes }
function CharCount(const S: AnsiString): SizeInt;
var
  I: SizeInt;
begin
  Result := 0;
  for I := 1 to Length(S) do
    if Ord(S[I]) and $C0 <> $80 then Inc(Result);
end;

function IsEmail(const S: AnsiString): Boolean;
var
  P, I: SizeInt;
  Labels: TStringArray;
  Name, Host: AnsiString;
begin
  Result := False;
  P := Pos('@', S);
  if (P < 2) or (P > 65) or (Length(S) > 254) then Exit;
  Name := Copy(S, 1, P - 1);
  Host := Copy(S, P + 1, Length(S));
  for I := 1 to Length(Name) do
    if not (Name[I] in ['a'..'z', 'A'..'Z', '0'..'9', '.', '_', '%', '+', '-', '''', '!', '#', '$', '&', '*', '/', '=', '?', '^', '`', '{', '|', '}', '~']) then Exit;
  if (Name[1] = '.') or (Name[Length(Name)] = '.') or (Pos('..', Name) > 0) then Exit;
  Labels := SplitString(Host, '.');
  if Length(Labels) < 2 then Exit;
  for P := 0 to High(Labels) do
  begin
    if (Labels[P] = '') or (Length(Labels[P]) > 63) or (Labels[P][1] = '-') or (Labels[P][Length(Labels[P])] = '-') then Exit;
    for I := 1 to Length(Labels[P]) do
      if not (Labels[P][I] in ['a'..'z', 'A'..'Z', '0'..'9', '-']) then Exit;
  end;
  Result := Length(Labels[High(Labels)]) >= 2;
end;

function IsHttpUrl(const S: AnsiString): Boolean;
var
  Rest: AnsiString;
  I: SizeInt;
begin
  Result := False;
  if Length(S) > 2048 then Exit;
  if AnsiStartsText('https://', S) then Rest := Copy(S, 9, Length(S))
  else if AnsiStartsText('http://', S) then Rest := Copy(S, 8, Length(S))
  else Exit;
  for I := 1 to Length(S) do
    if (S[I] <= ' ') or (S[I] in ['"', '<', '>', '\', #127]) then Exit;
  Result := (Rest <> '') and not (Rest[1] in ['/', '?', '#', ':', '@', '.']);
end;

{ yyyy-mm-dd, a day that exists }
function IsDay(const S: AnsiString): Boolean;
var
  D: TDateTime;
  Y, M, Dd: Integer;
begin
  Result := (Length(S) = 10) and (S[5] = '-') and (S[8] = '-') and TryStrToInt(Copy(S, 1, 4), Y) and TryStrToInt(Copy(S, 6, 2), M) and
    TryStrToInt(Copy(S, 9, 2), Dd) and TryEncodeDate(Y, M, Dd, D);
end;

function LynValidate(const Data: TLynVal; const Rules: TLynVal): TLynVal;
var
  Errors, Val, Kept: TLynVal;
  I, J, K, P: SizeInt;
  Pair: TLynPair;
  Names, Args: TStringArray;
  Rest, Rule, S: AnsiString;
  IVal: Int64;
  Num, Limit: Double;
  FS: TFormatSettings;
  Opts: TStringArray;
  Found, IsNum, Good: Boolean;
  Re: TRegExpr;

  procedure AddErr(const Msg: AnsiString);
  var
    A: TLynVal;
  begin
    if Errors.Has(Pair.Key) then A := Errors[Pair.Key] else A := LynArr;
    A.Push(LynStr(Pair.Key + ' ' + Msg));
    Errors[Pair.Key] := A;
  end;

  function HasRule(const Name: AnsiString): Boolean;
  var
    X: SizeInt;
  begin
    Result := False;
    for X := 0 to High(Names) do
      if Names[X] = Name then Exit(True);
  end;

  { How large it is: a number's value, a text's characters, a list's length }
  function Size: Double;
  begin
    if IsNum then Result := Num
    else if Val.Kind in [lvArr, lvObj] then Result := Val.Len
    else Result := CharCount(S);
  end;

  function Counted: AnsiString;
  begin
    if IsNum then Result := '' else if Val.Kind in [lvArr, lvObj] then Result := ' entries' else Result := ' characters';
  end;

begin
  Errors := LynObj;
  Result := LynObj;
  FS := DefaultFormatSettings;
  FS.DecimalSeparator := '.';
  FS.ThousandSeparator := #0;
  if Rules.Kind <> lvObj then raise Exception.Create('LynValidate needs an object of rules');
  for I := 0 to Rules.Len - 1 do
  begin
    Pair := LynPairAt(Rules, I);
    if Data.Kind = lvObj then Val := Data.Get(Pair.Key, LynNull) else Val := LynNull;
    Names := nil;
    Args := nil;
    Rest := Pair.Val.AsStr;
    while Rest <> '' do
    begin
      // A pattern may contain |, so regex is the last rule
      P := Pos('|', Rest);
      if (P = 0) or (LowerCase(Copy(TrimLeft(Rest), 1, 6)) = 'regex:') then P := Length(Rest) + 1;
      Rule := Trim(Copy(Rest, 1, P - 1));
      Rest := Copy(Rest, P + 1, Length(Rest));
      if Rule = '' then Continue;
      SetLength(Names, Length(Names) + 1);
      SetLength(Args, Length(Names));
      K := Pos(':', Rule);
      if K = 0 then K := Length(Rule) + 1;
      Names[High(Names)] := LowerCase(Trim(Copy(Rule, 1, K - 1)));
      Args[High(Args)] := Copy(Rule, K + 1, Length(Rule));
      if AnsiIndexStr(Names[High(Names)], ['required', 'nullable', 'string', 'email', 'min', 'max', 'int', 'integer', 'numeric', 'bool', 'boolean', 'array', 'in', 'url', 'date', 'regex']) < 0 then
        raise Exception.Create('LynValidate has no rule ' + Names[High(Names)]);
      if (Names[High(Names)] = 'min') or (Names[High(Names)] = 'max') then
        if not TryStrToFloat(Trim(Args[High(Args)]), Limit, FS) then raise Exception.Create(Names[High(Names)] + ' needs a number');
    end;
    if Val.Kind in [lvArr, lvObj] then S := '' else S := Trim(Val.AsStr(''));
    if Val.IsNull or ((S = '') and not (Val.Kind in [lvArr, lvObj, lvBool])) or ((Val.Kind = lvArr) and (Val.Len = 0) and HasRule('required')) then
    begin
      if HasRule('required') then AddErr('is required');
      if (Data.Kind = lvObj) and Data.Has(Pair.Key) then Result[Pair.Key] := Val;
      Continue;
    end;
    Kept := Val;
    Num := 0;
    IVal := 0;
    // Whether min and max mean the value or the length depends on the rules, never on what was sent
    IsNum := HasRule('int') or HasRule('integer') or HasRule('numeric');
    if (Val.Kind in [lvArr, lvObj]) and not HasRule('array') then
    begin
      AddErr('must be a single value');
      Continue;
    end;
    if IsNum then
    begin
      Good := TryStrToFloat(S, Num, FS) and (Length(S) <= 40) and not IsNan(Num) and not IsInfinite(Num);
      for K := 1 to Length(S) do
        if not (S[K] in ['0'..'9', '+', '-', '.', 'e', 'E']) then Good := False;
      if HasRule('numeric') then
      begin
        if not Good then AddErr('must be numeric') else if Val.Kind = lvStr then
          if TryStrToInt64(S, IVal) then Kept := LynInt(IVal) else Kept := LynFloat(Num);
      end
      else
      begin
        Good := Good and TryStrToInt64(S, IVal) and (S[1] <> '+');
        if not Good then AddErr('must be an integer') else Kept := LynInt(IVal);
      end;
      if not Good then Continue;
    end;
    for J := 0 to High(Names) do
    begin
      if Names[J] = 'email' then
      begin
        if not IsEmail(S) then AddErr('must be a valid email address');
      end
      else if Names[J] = 'min' then
      begin
        if Size < StrToFloat(Trim(Args[J]), FS) then AddErr('must be at least ' + Trim(Args[J]) + Counted);
      end
      else if Names[J] = 'max' then
      begin
        if Size > StrToFloat(Trim(Args[J]), FS) then AddErr('must be at most ' + Trim(Args[J]) + Counted);
      end
      else if (Names[J] = 'bool') or (Names[J] = 'boolean') then
      begin
        if (S = 'true') or (S = '1') or (S = 'on') then Kept := LynBool(True)
        else if (S = 'false') or (S = '0') or (S = 'off') or (S = '') then Kept := LynBool(False)
        else AddErr('must be true or false');
      end
      else if Names[J] = 'array' then
      begin
        if Val.Kind <> lvArr then AddErr('must be a list');
      end
      else if Names[J] = 'in' then
      begin
        Opts := SplitString(Args[J], ',');
        Found := False;
        for K := 0 to High(Opts) do
          if Trim(Opts[K]) = S then Found := True;
        if not Found then AddErr('must be one of: ' + Args[J]);
      end
      else if Names[J] = 'url' then
      begin
        if not IsHttpUrl(S) then AddErr('must be a valid HTTP(S) URL');
      end
      else if Names[J] = 'date' then
      begin
        if not IsDay(S) then AddErr('must be a date (yyyy-mm-dd)');
      end
      else if Names[J] = 'regex' then
      begin
        // The pattern is the app's, the text the visitor's: a long one could keep it busy
        if Length(S) > 1000 then AddErr('is too long')
        else
        begin
          Re := TRegExpr.Create(Args[J]);
          try
            if not Re.Exec(S) then AddErr('format is invalid');
          finally
            Re.Free;
          end;
        end;
      end;
    end;
    Result[Pair.Key] := Kept;
  end;
  if Errors.Len > 0 then
    raise ELynRpcError.CreateWithDetails(422, 'Validation failed', Errors);
end;

{ OAuth 2.0 with PKCE }

function LynOAuthAuthorizeUrl(const AuthEndpoint, ClientId, RedirectUri, Scope: AnsiString; out State, Verifier: AnsiString): AnsiString;
begin
  State := LynRandomHex(16);
  Verifier := LynPkceVerifier;
  if Pos('?', AuthEndpoint) > 0 then Result := AuthEndpoint + '&' else Result := AuthEndpoint + '?';
  Result := Result +
    'response_type=code' +
    '&client_id=' + LynUrlEncode(ClientId) +
    '&redirect_uri=' + LynUrlEncode(RedirectUri) +
    '&scope=' + LynUrlEncode(Scope) +
    '&state=' + LynUrlEncode(State) +
    '&code_challenge=' + LynUrlEncode(LynPkceChallengeS256(Verifier)) +
    '&code_challenge_method=S256';
end;

function LynOAuthStart(const Provider, AuthEndpoint, ClientId, RedirectUri, Scope: AnsiString): AnsiString;
var
  State, Verifier: AnsiString;
begin
  Result := LynOAuthAuthorizeUrl(AuthEndpoint, ClientId, RedirectUri, Scope, State, Verifier);
  LynSessionSet('_oauth', LynObj([LynStr('provider'), LynStr(Provider), LynStr('state'), LynStr(State), LynStr('verifier'), LynStr(Verifier), LynStr('until'), LynInt(UnixNow + 600)]));
end;

function LynOAuthFinish(const Provider, TokenEndpoint, ClientId, ClientSecret, RedirectUri: AnsiString; AllowLocal: Boolean): TLynVal;
var
  Kept, Answer: TLynVal;
  Body: AnsiString;
  Ok: Boolean;
begin
  Kept := LynSessionGet('_oauth').Clone;
  // Used once, whatever comes of it
  LynSessionDelete('_oauth');
  if (Kept.Kind <> lvObj) or (Kept.GetStr('provider') <> Provider) or (Kept.GetInt('until') < UnixNow) or (GCurrentRequest.Query.GetStr('state') = '') or
     not LynConstTimeEq(Kept.GetStr('state'), GCurrentRequest.Query.GetStr('state')) then
    raise ELynRpcError.Create(403, 'This sign-in was not started here, or too long ago. Please start again.');
  if GCurrentRequest.Query.GetStr('code') = '' then raise ELynRpcError.Create(403, 'The sign-in was refused');
  Body := 'grant_type=authorization_code&code=' + LynUrlEncode(GCurrentRequest.Query.GetStr('code')) + '&redirect_uri=' + LynUrlEncode(RedirectUri) +
    '&client_id=' + LynUrlEncode(ClientId) + '&code_verifier=' + LynUrlEncode(Kept.GetStr('verifier'));
  if ClientSecret <> '' then Body := Body + '&client_secret=' + LynUrlEncode(ClientSecret);
  Answer := LynFetch('POST', TokenEndpoint, LynObj([LynStr('Content-Type'), LynStr('application/x-www-form-urlencoded'), LynStr('Accept'), LynStr('application/json')]), Body, 10000, 262144, AllowLocal);
  Result := LynJsonDecode(Answer.GetStr('body'), Ok);
  if (Answer.GetInt('status') <> 200) or not Ok or (Result.Kind <> lvObj) or (Result.GetStr('access_token') = '') then
    raise ELynRpcError.Create(502, 'The provider did not accept the sign-in');
end;

function LynOAuthId(const UserInfo: TLynVal; const Key: AnsiString): AnsiString;
var
  V: TLynVal;
begin
  V := LynNull;
  if UserInfo.Kind = lvObj then
    if Key <> '' then V := UserInfo[Key]
    else if UserInfo.Has('sub') then V := UserInfo['sub']
    else V := UserInfo['id'];
  Result := '';
  if V.Kind in [lvStr, lvInt] then Result := Trim(V.AsStr);
  if Result = '' then raise ELynRpcError.Create(502, 'The provider did not say who this is');
end;

function LynOAuthEmail(const UserInfo: TLynVal): AnsiString;
begin
  Result := '';
  if (UserInfo.Kind = lvObj) and ((UserInfo['email_verified'].Kind = lvBool) and UserInfo['email_verified'].BVal or (UserInfo.GetStr('email_verified') = 'true')) and IsEmail(UserInfo.GetStr('email')) then
    Result := LowerCase(UserInfo.GetStr('email'));
end;

{ Withdrawn tokens, for every process that uses the database }

procedure KeepRevoked(const Jti: AnsiString; Until_: Int64);
begin
  if not LynDbInstance.IsOpen or (LynDbInstance.Path = ':memory:') then Exit;
  LynDbInstance.Exec('CREATE TABLE IF NOT EXISTS _lyn_revoked (jti TEXT PRIMARY KEY, until INTEGER NOT NULL)');
  LynDbInstance.Exec('DELETE FROM _lyn_revoked WHERE until < ?', [LynInt(UnixNow)]);
  LynDbInstance.Exec('INSERT OR REPLACE INTO _lyn_revoked (jti, until) VALUES (?, ?)', [LynStr(Jti), LynInt(Until_)]);
end;

function WasRevoked(const Jti: AnsiString): Boolean;
begin
  if not LynDbInstance.IsOpen or (LynDbInstance.Path = ':memory:') then Exit(False);
  try
    Result := not LynDbInstance.QueryOne('SELECT 1 AS x FROM _lyn_revoked WHERE jti = ?', [LynStr(Jti)]).IsNull;
  except
    // (no table yet: nothing was withdrawn. Any other error is one: a token isn't good because nobody can ask)
    on E: ELynDbError do if Pos('no such table: _lyn_revoked', E.Message) > 0 then Result := False else raise;
  end;
end;

initialization
  InitCriticalSection(GAuthLock);
  GRolePerms := LynObj;
  GUserPerms := LynObj;
  GSessMem := LynObj;
  GRateBuckets := TFPHashObjectList.Create(True);
  GLynPermissionChecker := @is_allowed;
  GLynJwtKeep := @KeepRevoked;
  GLynJwtKept := @WasRevoked;

finalization
  GRateBuckets.Free;
  DoneCriticalSection(GAuthLock);

end.
