unit boot;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, StrUtils, DateUtils, Math,
  lyn_types, lyn_crypto, lyn_config, lyn_db, lyn_auth, lyn_html, lyn_batteries;

procedure BootstrapInit;

// Shared Kanban domain engine helpers (used by queue jobs, cron tasks, RPCs & REST routes)
procedure KanbanLogActivity(ProjectId: Int64; TaskId: Int64; const Actor, Action, Summary: AnsiString);
function KanbanMoveTask(TaskId, TargetColId, BeforeTaskId: Int64; const ActorName: AnsiString): TLynVal;
function KanbanCaptureSnapshot(ProjectId: Int64; const ActorName: AnsiString): TLynVal;
function KanbanNowUnix: Int64;
function KanbanDateOffset(Days: Integer): AnsiString;
function KanbanFormatTs(UnixTs: Int64): AnsiString;
function KanbanBuildProjectCsv(ProjectId: Int64; out ProjectCode: AnsiString; out RowCount: Int64): AnsiString;

implementation

function KanbanNowUnix: Int64;
begin
  Result := DateTimeToUnix(Now, False);
end;

function KanbanDateOffset(Days: Integer): AnsiString;
begin
  Result := FormatDateTime('yyyy-mm-dd', IncDay(Date, Days));
end;

function KanbanFormatTs(UnixTs: Int64): AnsiString;
begin
  if UnixTs <= 0 then Exit('');
  Result := FormatDateTime('mmm d, hh:nn', UnixToDateTime(UnixTs, False));
end;

procedure KanbanLogActivity(ProjectId: Int64; TaskId: Int64; const Actor, Action, Summary: AnsiString);
var
  TidVal: TLynVal;
  NowTs: Int64;
begin
  if TaskId > 0 then TidVal := LynInt(TaskId) else TidVal := LynNull;
  NowTs := KanbanNowUnix;
  DbExec(
    'INSERT INTO activities (project_id, task_id, actor_name, action, summary, created_at) VALUES (?, ?, ?, ?, ?, ?)',
    [LynInt(ProjectId), TidVal, LynStr(Actor), LynStr(Action), LynStr(Summary), LynInt(NowTs)]
  );
  DbExec(
    'INSERT INTO activity_log (project_id, task_id, actor_name, action, summary, created_at) VALUES (?, ?, ?, ?, ?, ?)',
    [LynInt(ProjectId), TidVal, LynStr(Actor), LynStr(Action), LynStr(Summary), LynInt(NowTs)]
  );
  LynLivePublish('activities', LynObj([
    LynStr('project_id'), LynInt(ProjectId),
    LynStr('actor'), LynStr(Actor),
    LynStr('action'), LynStr(Action),
    LynStr('summary'), LynStr(Summary)
  ]));
end;

function KanbanMoveTask(TaskId, TargetColId, BeforeTaskId: Int64; const ActorName: AnsiString): TLynVal;
var
  Task, TargetCol, DestRows, SrcRows, Row: TLynVal;
  SourceColId, ProjectId, WipLimit, NowTs: Int64;
  DestIds: array of Int64;
  I, N, InsertAt, PosVal, ColCount: SizeInt;
  Rid: Int64;
  Verb, CapVerb, ColName, TaskCode, TaskTitle: AnsiString;
begin
  Task := DbOne('SELECT * FROM tasks WHERE id = ?', [LynInt(TaskId)]);
  if Task.IsNull then
    raise ELynRpcError.Create(404, 'Task not found.');

  TargetCol := DbOne('SELECT * FROM columns WHERE id = ?', [LynInt(TargetColId)]);
  if TargetCol.IsNull or (TargetCol.GetInt('project_id', 0) <> Task.GetInt('project_id', -1)) then
    raise ELynRpcError.Create(400, 'Invalid target column for this project.');

  SourceColId := Task.GetInt('column_id', 0);
  ProjectId := Task.GetInt('project_id', 0);
  NowTs := KanbanNowUnix;

  LynDbInstance.BeginTx;
  try
    // 1. Collect ordered IDs currently in target column (excluding dragged task)
    DestRows := DbQuery(
      'SELECT id FROM tasks WHERE column_id = ? ORDER BY position ASC, id ASC',
      [LynInt(TargetColId)]
    );
    DestIds := nil;
    for I := 0 to DestRows.Len - 1 do
    begin
      Rid := DestRows.At[I].GetInt('id', 0);
      if Rid <> TaskId then
      begin
        N := Length(DestIds);
        SetLength(DestIds, N + 1);
        DestIds[N] := Rid;
      end;
    end;

    // 2. Insert dragged task immediately before BeforeTaskId (or at the bottom)
    InsertAt := Length(DestIds);
    if (BeforeTaskId > 0) and (BeforeTaskId <> TaskId) then
    begin
      for I := 0 to High(DestIds) do
        if DestIds[I] = BeforeTaskId then
        begin
          InsertAt := I;
          Break;
        end;
    end;

    N := Length(DestIds);
    SetLength(DestIds, N + 1);
    for I := N downto InsertAt + 1 do
      DestIds[I] := DestIds[I - 1];
    DestIds[InsertAt] := TaskId;

    // 3. Persist destination column order + column_id
    for I := 0 to High(DestIds) do
    begin
      PosVal := (I + 1) * 10;
      if DestIds[I] = TaskId then
        DbExec(
          'UPDATE tasks SET column_id = ?, position = ?, updated_at = ? WHERE id = ?',
          [LynInt(TargetColId), LynInt(PosVal), LynInt(NowTs), LynInt(TaskId)]
        )
      else
        DbExec(
          'UPDATE tasks SET position = ? WHERE id = ?',
          [LynInt(PosVal), LynInt(DestIds[I])]
        );
    end;

    // 4. Re-pack source column if moved across columns
    if SourceColId <> TargetColId then
    begin
      SrcRows := DbQuery(
        'SELECT id FROM tasks WHERE column_id = ? ORDER BY position ASC, id ASC',
        [LynInt(SourceColId)]
      );
      for I := 0 to SrcRows.Len - 1 do
      begin
        Row := SrcRows.At[I];
        DbExec(
          'UPDATE tasks SET position = ? WHERE id = ?',
          [LynInt((I + 1) * 10), LynInt(Row.GetInt('id', 0))]
        );
      end;
    end;

    ColCount := Length(DestIds);
    LynDbInstance.CommitTx;
  except
    LynDbInstance.RollbackTx;
    raise;
  end;

  if SourceColId = TargetColId then
  begin
    Verb := 'reordered';
    CapVerb := 'Reordered';
  end
  else
  begin
    Verb := 'moved';
    CapVerb := 'Moved';
  end;

  ColName := TargetCol.GetStr('name', '');
  TaskCode := Task.GetStr('code', '');
  TaskTitle := Task.GetStr('title', '');
  KanbanLogActivity(
    ProjectId,
    TaskId,
    ActorName,
    Verb + '_task',
    CapVerb + ' ' + TaskCode + ' (' + TaskTitle + ') in ' + ColName
  );
  LynLivePublish('tasks', LynObj([LynStr('task_id'), LynInt(TaskId), LynStr('column_id'), LynInt(TargetColId)]));

  WipLimit := TargetCol.GetInt('wip_limit', 0);
  Result := LynObj([
    LynStr('moved'), LynBool(True),
    LynStr('wipExceeded'), LynBool((WipLimit > 0) and (ColCount > WipLimit)),
    LynStr('wipLimit'), LynInt(WipLimit),
    LynStr('columnCount'), LynInt(ColCount),
    LynStr('columnName'), LynStr(ColName)
  ]);
end;

function KanbanCaptureSnapshot(ProjectId: Int64; const ActorName: AnsiString): TLynVal;
var
  ActiveSprint, DoneCols, Tasks, Row: TLynVal;
  SprintId, TotalPts, DonePts, RemPts, I, J, Cid, Pts: Int64;
  IsDone: Boolean;
  SnapDate: AnsiString;
  SnapId: Int64;
begin
  ActiveSprint := DbOne(
    'SELECT * FROM sprints WHERE project_id = ? AND status = ''active'' ORDER BY id DESC LIMIT 1',
    [LynInt(ProjectId)]
  );
  if ActiveSprint.IsNull then
    SprintId := 0
  else
    SprintId := ActiveSprint.GetInt('id', 0);

  DoneCols := DbQuery('SELECT id FROM columns WHERE project_id = ? AND is_done = 1', [LynInt(ProjectId)]);
  Tasks := DbQuery('SELECT column_id, story_points FROM tasks WHERE project_id = ?', [LynInt(ProjectId)]);

  TotalPts := 0;
  DonePts := 0;
  for I := 0 to Tasks.Len - 1 do
  begin
    Row := Tasks.At[I];
    Cid := Row.GetInt('column_id', 0);
    Pts := Row.GetInt('story_points', 0);
    TotalPts := TotalPts + Pts;
    IsDone := False;
    for J := 0 to DoneCols.Len - 1 do
      if DoneCols.At[J].GetInt('id', 0) = Cid then
      begin
        IsDone := True;
        Break;
      end;
    if IsDone then DonePts := DonePts + Pts;
  end;
  RemPts := TotalPts - DonePts;
  SnapDate := FormatDateTime('yyyy-mm-dd', Date);

  SnapId := DbInsert(
    'INSERT INTO sprint_snapshots (project_id, sprint_id, snapshot_date, remaining_pts, completed_pts, total_pts, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
    [LynInt(ProjectId), LynInt(SprintId), LynStr(SnapDate), LynInt(RemPts), LynInt(DonePts), LynInt(TotalPts), LynInt(KanbanNowUnix)]
  );
  KanbanLogActivity(
    ProjectId,
    0,
    ActorName,
    'snapshot',
    'Captured burndown snapshot (' + IntToStr(DonePts) + '/' + IntToStr(TotalPts) + ' pts done, ' + IntToStr(RemPts) + ' pts remaining)'
  );
  Result := LynObj([
    LynStr('id'), LynInt(SnapId),
    LynStr('snapshot_date'), LynStr(SnapDate),
    LynStr('remaining_pts'), LynInt(RemPts),
    LynStr('completed_pts'), LynInt(DonePts),
    LynStr('total_pts'), LynInt(TotalPts)
  ]);
end;

function KanbanBuildProjectCsv(ProjectId: Int64; out ProjectCode: AnsiString; out RowCount: Int64): AnsiString;
var
  Proj, Cols, Users, Sprints, Tasks, T, C: TLynVal;
  ColMap, UserMap, SprintMap: TLynVal;
  SB: TStringBuilder;
  I: SizeInt;
  CidKey, AidKey, SidKey, ColName, SprintName, AssigneeName: AnsiString;
begin
  Proj := DbOne('SELECT * FROM projects WHERE id = ?', [LynInt(ProjectId)]);
  if Proj.IsNull then
    ProjectCode := 'PROJ'
  else
    ProjectCode := Proj.GetStr('code', 'PROJ');

  ColMap := LynObj;
  Cols := DbQuery('SELECT id, name FROM columns WHERE project_id = ?', [LynInt(ProjectId)]);
  for I := 0 to Cols.Len - 1 do
  begin
    C := Cols.At[I];
    ColMap[IntToStr(C.GetInt('id', 0))] := LynStr(C.GetStr('name', 'Unknown'));
  end;

  UserMap := LynObj;
  Users := DbQuery('SELECT id, name FROM users');
  for I := 0 to Users.Len - 1 do
  begin
    C := Users.At[I];
    UserMap[IntToStr(C.GetInt('id', 0))] := LynStr(C.GetStr('name', 'Unassigned'));
  end;

  SprintMap := LynObj;
  Sprints := DbQuery('SELECT id, name FROM sprints WHERE project_id = ?', [LynInt(ProjectId)]);
  for I := 0 to Sprints.Len - 1 do
  begin
    C := Sprints.At[I];
    SprintMap[IntToStr(C.GetInt('id', 0))] := LynStr(C.GetStr('name', 'Backlog'));
  end;

  Tasks := DbQuery(
    'SELECT * FROM tasks WHERE project_id = ? ORDER BY column_id ASC, position ASC, id ASC',
    [LynInt(ProjectId)]
  );
  RowCount := Tasks.Len;

  SB := TStringBuilder.Create(1024);
  try
    SB.Append('Code,Title,Column,Sprint,Type,Priority,Points,Assignee,Due Date,Labels' + #10);
    for I := 0 to Tasks.Len - 1 do
    begin
      T := Tasks.At[I];
      CidKey := IntToStr(T.GetInt('column_id', 0));
      ColName := ColMap.GetStr(CidKey, 'Unknown');

      if T['sprint_id'].IsNull or (T.GetInt('sprint_id', 0) = 0) then
        SprintName := 'Backlog'
      else
      begin
        SidKey := IntToStr(T.GetInt('sprint_id', 0));
        SprintName := SprintMap.GetStr(SidKey, 'Backlog');
      end;

      if T['assignee_id'].IsNull or (T.GetInt('assignee_id', 0) = 0) then
        AssigneeName := 'Unassigned'
      else
      begin
        AidKey := IntToStr(T.GetInt('assignee_id', 0));
        AssigneeName := UserMap.GetStr(AidKey, 'Unassigned');
      end;

      SB.Append(LynSafeCsvCell(T.GetStr('code', '')) + ',');
      SB.Append(LynSafeCsvCell(T.GetStr('title', '')) + ',');
      SB.Append(LynSafeCsvCell(ColName) + ',');
      SB.Append(LynSafeCsvCell(SprintName) + ',');
      SB.Append(LynSafeCsvCell(T.GetStr('type', '')) + ',');
      SB.Append(LynSafeCsvCell(T.GetStr('priority', '')) + ',');
      SB.Append(IntToStr(T.GetInt('story_points', 0)) + ',');
      SB.Append(LynSafeCsvCell(AssigneeName) + ',');
      SB.Append(LynSafeCsvCell(T.GetStr('due_date', '')) + ',');
      SB.Append(LynSafeCsvCell(T.GetStr('labels', '')) + #10);
    end;
    Result := SB.ToString;
  finally
    SB.Free;
  end;
end;

{ Durable Background Job Handlers }

function PrioRank(const P: AnsiString): Integer;
var
  L: AnsiString;
begin
  L := LowerCase(P);
  if L = 'urgent' then Exit(0);
  if L = 'high' then Exit(1);
  if L = 'medium' then Exit(2);
  Result := 3;
end;

function HandleAutoBalanceJob(JobId: Int64; const Payload: TLynVal): TLynVal;
var
  ProjectId: Int64;
  Actor: AnsiString;
  Users, ActiveSprint, DoneCols, Tasks, Unassigned, Assignments: TLynVal;
  LoadMap, CapMap, NameMap, T, U, Tmp: TLynVal;
  I, J, K, Uid, Aid, Pts, BestUid, CurPts, CapPts, AssignedCnt, Pct: Int64;
  IsDone: Boolean;
  BestRatio, Ratio: Double;
  SummaryList: AnsiString;
begin
  ProjectId := Payload.GetInt('project_id', 1);
  Actor := Payload.GetStr('actor', 'Auto-Balancer');

  LynQueueUpdateProgress(JobId, 10, 'Loading sprint workload & member capacities...');
  Users := DbQuery('SELECT id, name, capacity_pts FROM users ORDER BY id ASC');
  ActiveSprint := DbOne(
    'SELECT id FROM sprints WHERE project_id = ? AND status = ''active'' LIMIT 1',
    [LynInt(ProjectId)]
  );
  DoneCols := DbQuery('SELECT id FROM columns WHERE project_id = ? AND is_done = 1', [LynInt(ProjectId)]);
  Tasks := DbQuery('SELECT * FROM tasks WHERE project_id = ? ORDER BY id ASC', [LynInt(ProjectId)]);

  LoadMap := LynObj;
  CapMap := LynObj;
  NameMap := LynObj;
  for I := 0 to Users.Len - 1 do
  begin
    U := Users.At[I];
    Uid := U.GetInt('id', 0);
    LoadMap[IntToStr(Uid)] := LynInt(0);
    CapPts := U.GetInt('capacity_pts', 20);
    if CapPts < 1 then CapPts := 1;
    CapMap[IntToStr(Uid)] := LynInt(CapPts);
    NameMap[IntToStr(Uid)] := LynStr(U.GetStr('name', 'Member'));
  end;

  Unassigned := LynArr;
  for I := 0 to Tasks.Len - 1 do
  begin
    T := Tasks.At[I];
    IsDone := False;
    for J := 0 to DoneCols.Len - 1 do
      if DoneCols.At[J].GetInt('id', 0) = T.GetInt('column_id', 0) then
      begin
        IsDone := True;
        Break;
      end;
    if IsDone then Continue;

    Aid := T.GetInt('assignee_id', 0);
    if (Aid > 0) and LoadMap.Has(IntToStr(Aid)) then
      LoadMap[IntToStr(Aid)] := LynInt(LoadMap.GetInt(IntToStr(Aid), 0) + T.GetInt('story_points', 0))
    else
      Unassigned.Push(T);
  end;

  // Sort unassigned urgent -> high -> medium -> low
  for I := 0 to Unassigned.Len - 2 do
    for J := I + 1 to Unassigned.Len - 1 do
      if PrioRank(Unassigned.At[J].GetStr('priority', 'medium')) < PrioRank(Unassigned.At[I].GetStr('priority', 'medium')) then
      begin
        Tmp := Unassigned.At[I];
        Unassigned.At[I] := Unassigned.At[J];
        Unassigned.At[J] := Tmp;
      end;

  if Unassigned.Len = 0 then
  begin
    LynQueueUpdateProgress(JobId, 100, 'All open tasks already have assignees.');
    Exit(LynObj([
      LynStr('assigned'), LynInt(0),
      LynStr('projectId'), LynInt(ProjectId),
      LynStr('summary'), LynStr('No unassigned tasks remaining.')
    ]));
  end;

  AssignedCnt := 0;
  Assignments := LynArr;
  SummaryList := '';

  for I := 0 to Unassigned.Len - 1 do
  begin
    T := Unassigned.At[I];
    Pts := T.GetInt('story_points', 3);
    Pct := 15 + Round(((I + 1) / Unassigned.Len) * 80);
    LynQueueUpdateProgress(JobId, Integer(Pct), 'Balancing ' + T.GetStr('code', '') + ' (' + IntToStr(Pts) + ' pts)...');

    BestUid := 0;
    BestRatio := 1e18;
    for K := 0 to Users.Len - 1 do
    begin
      Uid := Users.At[K].GetInt('id', 0);
      CurPts := LoadMap.GetInt(IntToStr(Uid), 0);
      CapPts := CapMap.GetInt(IntToStr(Uid), 1);
      Ratio := (CurPts + Pts) / CapPts;
      if Ratio < BestRatio then
      begin
        BestRatio := Ratio;
        BestUid := Uid;
      end;
    end;

    if BestUid > 0 then
    begin
      if (T['sprint_id'].IsNull or (T.GetInt('sprint_id', 0) = 0)) and (not ActiveSprint.IsNull) then
        DbExec(
          'UPDATE tasks SET assignee_id = ?, sprint_id = ?, updated_at = ? WHERE id = ?',
          [LynInt(BestUid), LynInt(ActiveSprint.GetInt('id', 0)), LynInt(KanbanNowUnix), LynInt(T.GetInt('id', 0))]
        )
      else
        DbExec(
          'UPDATE tasks SET assignee_id = ?, updated_at = ? WHERE id = ?',
          [LynInt(BestUid), LynInt(KanbanNowUnix), LynInt(T.GetInt('id', 0))]
        );
      LoadMap[IntToStr(BestUid)] := LynInt(LoadMap.GetInt(IntToStr(BestUid), 0) + Pts);
      Inc(AssignedCnt);
      Assignments.Push(LynStr(T.GetStr('code', '') + ' -> ' + NameMap.GetStr(IntToStr(BestUid), 'Member')));
      if AssignedCnt <= 4 then
      begin
        if SummaryList <> '' then SummaryList := SummaryList + ', ';
        SummaryList := SummaryList + T.GetStr('code', '') + ' -> ' + NameMap.GetStr(IntToStr(BestUid), 'Member');
      end;
    end;
  end;

  KanbanLogActivity(ProjectId, 0, Actor, 'auto_balance', 'Auto-balanced ' + IntToStr(AssignedCnt) + ' task(s): ' + SummaryList);
  LynQueueUpdateProgress(JobId, 100, 'Assigned ' + IntToStr(AssignedCnt) + ' task(s) across team.');
  Result := LynObj([
    LynStr('assigned'), LynInt(AssignedCnt),
    LynStr('projectId'), LynInt(ProjectId),
    LynStr('assignments'), Assignments,
    LynStr('summary'), LynStr('Balanced ' + IntToStr(AssignedCnt) + ' unassigned task(s) across team capacity.')
  ]);
end;

function HandleExportCsvJob(JobId: Int64; const Payload: TLynVal): TLynVal;
var
  ProjectId, RowCnt: Int64;
  Actor, Code, CsvText, RelPath: AnsiString;
begin
  ProjectId := Payload.GetInt('project_id', 1);
  Actor := Payload.GetStr('actor', 'System');

  LynQueueUpdateProgress(JobId, 20, 'Querying project tasks & statuses...');
  CsvText := KanbanBuildProjectCsv(ProjectId, Code, RowCnt);
  LynQueueUpdateProgress(JobId, 75, 'Writing CSV report to storage...');

  RelPath := 'exports/project_' + LowerCase(Code) + '_job_' + IntToStr(JobId) + '.csv';
  LynStoragePut(RelPath, CsvText);

  KanbanLogActivity(ProjectId, 0, Actor, 'export_csv', 'Exported ' + Code + ' CSV report (' + IntToStr(RowCnt) + ' tasks)');
  LynQueueUpdateProgress(JobId, 100, 'Export ready for download.');
  Result := LynObj([
    LynStr('projectCode'), LynStr(Code),
    LynStr('rows'), LynInt(RowCnt),
    LynStr('storagePath'), LynStr(RelPath),
    LynStr('downloadUrl'), LynStr('/api/exports/' + IntToStr(JobId) + '/download'),
    LynStr('summary'), LynStr('Exported ' + Code + ' CSV (' + IntToStr(RowCnt) + ' tasks).')
  ]);
end;

function HandleCleanupJob(JobId: Int64; const Payload: TLynVal): TLynVal;
var
  ProjectId, DoneCnt: Int64;
  Actor: AnsiString;
begin
  ProjectId := Payload.GetInt('project_id', 1);
  Actor := Payload.GetStr('actor', 'System');

  LynQueueUpdateProgress(JobId, 30, 'Auditing completed tasks & live channels...');
  DoneCnt := DbScalar(
    'SELECT COUNT(*) FROM tasks t JOIN columns c ON c.id = t.column_id WHERE t.project_id = ? AND c.is_done = 1',
    [LynInt(ProjectId)]
  ).AsInt(0);
  LynQueueUpdateProgress(JobId, 75, 'Capturing sprint burndown snapshot...');
  KanbanCaptureSnapshot(ProjectId, Actor);
  KanbanLogActivity(ProjectId, 0, Actor, 'cleanup_completed', 'Cleanup verified ' + IntToStr(DoneCnt) + ' completed task(s) and updated snapshot');
  LynQueueUpdateProgress(JobId, 100, 'Cleanup & snapshot complete.');
  Result := LynObj([
    LynStr('doneTasks'), LynInt(DoneCnt),
    LynStr('projectId'), LynInt(ProjectId),
    LynStr('summary'), LynStr('Audited ' + IntToStr(DoneCnt) + ' completed task(s) and captured fresh burndown snapshot.')
  ]);
end;

{ Scheduled Cron Tasks }

procedure CronPruneLive;
begin
  LynLiveClear;
  KanbanLogActivity(1, 0, 'Cron Scheduler', 'prune_live', 'Pruned expired realtime live() cursor events');
end;

procedure CronOverdueAudit;
var
  TodayStr: AnsiString;
  OverdueCnt: Int64;
begin
  TodayStr := FormatDateTime('yyyy-mm-dd', Date);
  OverdueCnt := DbScalar(
    'SELECT COUNT(*) FROM tasks t JOIN columns c ON c.id = t.column_id WHERE c.is_done = 0 AND t.due_date IS NOT NULL AND t.due_date <> '''' AND t.due_date < ?',
    [LynStr(TodayStr)]
  ).AsInt(0);
  KanbanLogActivity(1, 0, 'Cron Scheduler', 'cron_check', 'Scheduled overdue audit found ' + IntToStr(OverdueCnt) + ' task(s) past due date');
end;

procedure CronSprintSnapshot;
begin
  KanbanCaptureSnapshot(1, 'Cron Scheduler');
end;

{ Authorization Gates }

function GateManageBoard(const User, Resource: TLynVal): Boolean;
var
  R: AnsiString;
begin
  if User.IsNull then Exit(False);
  R := LowerCase(User.GetStr('role', ''));
  Result := (R = 'admin') or (R = 'lead');
end;

function GateAdminWorkspace(const User, Resource: TLynVal): Boolean;
begin
  if User.IsNull then Exit(False);
  Result := LowerCase(User.GetStr('role', '')) = 'admin';
end;

{ Schema & Rich Seed Data }

procedure CreateSchema;
begin
  DbExec(
    'CREATE TABLE IF NOT EXISTS users (' +
    'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'name TEXT NOT NULL, ' +
    'email TEXT NOT NULL UNIQUE, ' +
    'password_hash TEXT NOT NULL, ' +
    'role TEXT NOT NULL DEFAULT ''member'', ' +
    'title TEXT NOT NULL DEFAULT '''', ' +
    'avatar_color TEXT NOT NULL DEFAULT ''#6366f1'', ' +
    'capacity_pts INTEGER NOT NULL DEFAULT 20)'
  );

  DbExec(
    'CREATE TABLE IF NOT EXISTS projects (' +
    'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'code TEXT NOT NULL UNIQUE, ' +
    'name TEXT NOT NULL, ' +
    'description TEXT NOT NULL DEFAULT '''', ' +
    'color TEXT NOT NULL DEFAULT ''#6366f1'', ' +
    'lead_id INTEGER, ' +
    'next_seq INTEGER NOT NULL DEFAULT 101, ' +
    'created_at INTEGER NOT NULL)'
  );

  DbExec(
    'CREATE TABLE IF NOT EXISTS columns (' +
    'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'project_id INTEGER NOT NULL, ' +
    'slug TEXT NOT NULL, ' +
    'name TEXT NOT NULL, ' +
    'color TEXT NOT NULL DEFAULT ''#64748b'', ' +
    'wip_limit INTEGER NOT NULL DEFAULT 0, ' +
    'position INTEGER NOT NULL DEFAULT 0, ' +
    'is_done INTEGER NOT NULL DEFAULT 0)'
  );
  DbExec('CREATE INDEX IF NOT EXISTS idx_columns_proj ON columns(project_id, position)');

  DbExec(
    'CREATE TABLE IF NOT EXISTS sprints (' +
    'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'project_id INTEGER NOT NULL, ' +
    'name TEXT NOT NULL, ' +
    'goal TEXT NOT NULL DEFAULT '''', ' +
    'start_date TEXT NOT NULL, ' +
    'end_date TEXT NOT NULL, ' +
    'status TEXT NOT NULL DEFAULT ''planned'')'
  );
  DbExec('CREATE INDEX IF NOT EXISTS idx_sprints_proj ON sprints(project_id, status)');

  DbExec(
    'CREATE TABLE IF NOT EXISTS tasks (' +
    'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'project_id INTEGER NOT NULL, ' +
    'column_id INTEGER NOT NULL, ' +
    'sprint_id INTEGER, ' +
    'code TEXT NOT NULL UNIQUE, ' +
    'title TEXT NOT NULL, ' +
    'description TEXT NOT NULL DEFAULT '''', ' +
    'priority TEXT NOT NULL DEFAULT ''medium'', ' +
    'type TEXT NOT NULL DEFAULT ''feature'', ' +
    'story_points INTEGER NOT NULL DEFAULT 3, ' +
    'assignee_id INTEGER, ' +
    'reporter_id INTEGER, ' +
    'due_date TEXT, ' +
    'labels TEXT NOT NULL DEFAULT '''', ' +
    'position INTEGER NOT NULL DEFAULT 0, ' +
    'checklist_json TEXT NOT NULL DEFAULT ''[]'', ' +
    'created_at INTEGER NOT NULL, ' +
    'updated_at INTEGER NOT NULL)'
  );
  DbExec('CREATE INDEX IF NOT EXISTS idx_tasks_proj_col ON tasks(project_id, column_id, position)');
  DbExec('CREATE INDEX IF NOT EXISTS idx_tasks_sprint ON tasks(sprint_id)');
  DbExec('CREATE INDEX IF NOT EXISTS idx_tasks_assignee ON tasks(assignee_id)');

  DbExec(
    'CREATE TABLE IF NOT EXISTS task_checklists (' +
    'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'task_id INTEGER NOT NULL, ' +
    'text TEXT NOT NULL, ' +
    'done INTEGER NOT NULL DEFAULT 0, ' +
    'position INTEGER NOT NULL DEFAULT 0)'
  );
  DbExec('CREATE INDEX IF NOT EXISTS idx_checklists_task ON task_checklists(task_id, position)');

  DbExec(
    'CREATE TABLE IF NOT EXISTS task_comments (' +
    'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'task_id INTEGER NOT NULL, ' +
    'user_id INTEGER NOT NULL, ' +
    'body TEXT NOT NULL, ' +
    'created_at INTEGER NOT NULL)'
  );
  DbExec('CREATE INDEX IF NOT EXISTS idx_comments_task ON task_comments(task_id, created_at)');

  DbExec(
    'CREATE TABLE IF NOT EXISTS task_attachments (' +
    'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'task_id INTEGER NOT NULL, ' +
    'user_id INTEGER NOT NULL, ' +
    'file_name TEXT NOT NULL, ' +
    'storage_path TEXT NOT NULL, ' +
    'mime_type TEXT NOT NULL, ' +
    'size_bytes INTEGER NOT NULL DEFAULT 0, ' +
    'created_at INTEGER NOT NULL)'
  );
  DbExec('CREATE INDEX IF NOT EXISTS idx_attachments_task ON task_attachments(task_id)');

  DbExec(
    'CREATE TABLE IF NOT EXISTS sprint_snapshots (' +
    'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'project_id INTEGER NOT NULL, ' +
    'sprint_id INTEGER NOT NULL DEFAULT 0, ' +
    'snapshot_date TEXT NOT NULL, ' +
    'remaining_pts INTEGER NOT NULL DEFAULT 0, ' +
    'completed_pts INTEGER NOT NULL DEFAULT 0, ' +
    'total_pts INTEGER NOT NULL DEFAULT 0, ' +
    'created_at INTEGER NOT NULL)'
  );
  DbExec('CREATE INDEX IF NOT EXISTS idx_snapshots_proj ON sprint_snapshots(project_id, id)');

  DbExec(
    'CREATE TABLE IF NOT EXISTS activities (' +
    'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'project_id INTEGER NOT NULL, ' +
    'task_id INTEGER, ' +
    'actor_name TEXT NOT NULL, ' +
    'action TEXT NOT NULL, ' +
    'summary TEXT NOT NULL, ' +
    'created_at INTEGER NOT NULL)'
  );
  DbExec('CREATE INDEX IF NOT EXISTS idx_activities_proj ON activities(project_id, created_at)');

  DbExec(
    'CREATE TABLE IF NOT EXISTS activity_log (' +
    'id INTEGER PRIMARY KEY AUTOINCREMENT, ' +
    'project_id INTEGER NOT NULL, ' +
    'task_id INTEGER, ' +
    'actor_name TEXT NOT NULL, ' +
    'action TEXT NOT NULL, ' +
    'summary TEXT NOT NULL, ' +
    'created_at INTEGER NOT NULL)'
  );
end;

procedure SeedIfEmpty;
var
  NowTs: Int64;
  PwHash: AnsiString;
  uMaya, uJordan, uAisha, uLucas, uNadia, uRafael: Int64;
  pSfl, pApi, pMob: Int64;
  sSflPrev, sSflAct, sSflNext, sApiAct, sMobAct: Int64;
  cSflBack, cSflTodo, cSflProg, cSflRev, cSflDone: Int64;
  cApiBack, cApiTodo, cApiProg, cApiRev, cApiDone: Int64;
  cMobBack, cMobTodo, cMobProg, cMobRev, cMobDone: Int64;
  t104, t108, t109, t111, t114, t203: Int64;
  SpecMd: AnsiString;

  function AddUser(const Name, Email, Role, Title, Color: AnsiString; Cap: Int64): Int64;
  begin
    Result := DbInsert(
      'INSERT INTO users (name, email, password_hash, role, title, avatar_color, capacity_pts) VALUES (?, ?, ?, ?, ?, ?, ?)',
      [LynStr(Name), LynStr(Email), LynStr(PwHash), LynStr(Role), LynStr(Title), LynStr(Color), LynInt(Cap)]
    );
  end;

  function AddCol(Pid: Int64; const Slug, Name, Color: AnsiString; Wip, Pos, IsDone: Int64): Int64;
  begin
    Result := DbInsert(
      'INSERT INTO columns (project_id, slug, name, color, wip_limit, position, is_done) VALUES (?, ?, ?, ?, ?, ?, ?)',
      [LynInt(Pid), LynStr(Slug), LynStr(Name), LynStr(Color), LynInt(Wip), LynInt(Pos), LynInt(IsDone)]
    );
  end;

  function AddTask(
    Pid, Cid, Sid: Int64;
    const Code, Title, Desc, Prio, TType: AnsiString;
    Pts, Aid, Rid: Int64;
    const DueDate, Labels: AnsiString;
    Pos: Int64;
    const CheckJson: AnsiString
  ): Int64;
  var
    SidVal, AidVal, DueVal, Parsed, Item: TLynVal;
    Ok: Boolean;
    I: SizeInt;
  begin
    if Sid > 0 then SidVal := LynInt(Sid) else SidVal := LynNull;
    if Aid > 0 then AidVal := LynInt(Aid) else AidVal := LynNull;
    if DueDate <> '' then DueVal := LynStr(DueDate) else DueVal := LynNull;

    Result := DbInsert(
      'INSERT INTO tasks (project_id, column_id, sprint_id, code, title, description, priority, type, story_points, assignee_id, reporter_id, due_date, labels, position, checklist_json, created_at, updated_at) ' +
      'VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [
        LynInt(Pid), LynInt(Cid), SidVal, LynStr(Code), LynStr(Title), LynStr(Desc),
        LynStr(Prio), LynStr(TType), LynInt(Pts), AidVal, LynInt(Rid), DueVal,
        LynStr(Labels), LynInt(Pos), LynStr(CheckJson), LynInt(NowTs - 86400 * 4), LynInt(NowTs - 3600)
      ]
    );
    Parsed := LynJsonDecode(CheckJson, Ok);
    if Ok and (Parsed.Kind = lvArr) then
      for I := 0 to Parsed.Len - 1 do
      begin
        Item := Parsed.At[I];
        DbExec(
          'INSERT INTO task_checklists (task_id, text, done, position) VALUES (?, ?, ?, ?)',
          [LynInt(Result), LynStr(Item.GetStr('text', '')), LynInt(Ord(Item.GetBool('done', False))), LynInt((I + 1) * 10)]
        );
      end;
  end;

  procedure AddComment(Tid, Uid: Int64; const Body: AnsiString; HoursAgo: Int64);
  begin
    DbExec(
      'INSERT INTO task_comments (task_id, user_id, body, created_at) VALUES (?, ?, ?, ?)',
      [LynInt(Tid), LynInt(Uid), LynStr(Body), LynInt(NowTs - HoursAgo * 3600)]
    );
  end;

  procedure AddAct(Pid, Tid: Int64; const Actor, Action, Summary: AnsiString; MinsAgo: Int64);
  var
    Tv: TLynVal;
  begin
    if Tid > 0 then Tv := LynInt(Tid) else Tv := LynNull;
    DbExec(
      'INSERT INTO activities (project_id, task_id, actor_name, action, summary, created_at) VALUES (?, ?, ?, ?, ?, ?)',
      [LynInt(Pid), Tv, LynStr(Actor), LynStr(Action), LynStr(Summary), LynInt(NowTs - MinsAgo * 60)]
    );
    DbExec(
      'INSERT INTO activity_log (project_id, task_id, actor_name, action, summary, created_at) VALUES (?, ?, ?, ?, ?, ?)',
      [LynInt(Pid), Tv, LynStr(Actor), LynStr(Action), LynStr(Summary), LynInt(NowTs - MinsAgo * 60)]
    );
  end;

begin
  if DbScalar('SELECT COUNT(*) FROM users').AsInt(0) > 0 then Exit;

  NowTs := KanbanNowUnix;
  PwHash := LynHashPassword(LynDemoPassword('demo1234'));

  LynDbInstance.BeginTx;
  try
    uMaya := AddUser('Maya Lin', 'maya@sprintflow.io', 'admin', 'VP of Engineering', '#6366f1', 18);
    uJordan := AddUser('Jordan Cruz', 'jordan@sprintflow.io', 'lead', 'Staff Backend Eng', '#0ea5e9', 24);
    uAisha := AddUser('Aisha Patel', 'aisha@sprintflow.io', 'lead', 'Design Systems Lead', '#ec4899', 20);
    uLucas := AddUser('Lucas Meyer', 'lucas@sprintflow.io', 'member', 'Full-Stack Engineer', '#10b981', 22);
    uNadia := AddUser('Nadia Kim', 'nadia@sprintflow.io', 'member', 'Platform & SRE', '#f59e0b', 20);
    uRafael := AddUser('Rafael Silva', 'rafael@sprintflow.io', 'member', 'QA & Automation', '#8b5cf6', 16);

    pSfl := DbInsert(
      'INSERT INTO projects (code, name, description, color, lead_id, next_seq, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      [LynStr('SFL'), LynStr('SprintFlow Core'), LynStr('Core web platform, Kanban board, realtime sync, and billing workflows.'), LynStr('#6366f1'), LynInt(uMaya), LynInt(117), LynInt(NowTs - 86400 * 30)]
    );
    pApi := DbInsert(
      'INSERT INTO projects (code, name, description, color, lead_id, next_seq, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      [LynStr('API'), LynStr('Realtime API & Edge'), LynStr('High-throughput Redis/Mercure pub-sub gateway, OAuth PKCE, and webhook workers.'), LynStr('#0ea5e9'), LynInt(uJordan), LynInt(209), LynInt(NowTs - 86400 * 20)]
    );
    pMob := DbInsert(
      'INSERT INTO projects (code, name, description, color, lead_id, next_seq, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      [LynStr('MOB'), LynStr('Mobile Companion'), LynStr('Offline-first PWA, push notifications, and quick sprint triage.'), LynStr('#10b981'), LynInt(uAisha), LynInt(305), LynInt(NowTs - 86400 * 10)]
    );

    // Columns per project
    cSflBack := AddCol(pSfl, 'backlog', 'Backlog', '#64748b', 0, 10, 0);
    cSflTodo := AddCol(pSfl, 'todo', 'Ready', '#3b82f6', 5, 20, 0);
    cSflProg := AddCol(pSfl, 'in_progress', 'In Progress', '#f59e0b', 3, 30, 0);
    cSflRev  := AddCol(pSfl, 'review', 'In Review', '#8b5cf6', 3, 40, 0);
    cSflDone := AddCol(pSfl, 'done', 'Done', '#10b981', 0, 50, 1);

    cApiBack := AddCol(pApi, 'backlog', 'Backlog', '#64748b', 0, 10, 0);
    cApiTodo := AddCol(pApi, 'todo', 'Ready', '#3b82f6', 5, 20, 0);
    cApiProg := AddCol(pApi, 'in_progress', 'In Progress', '#f59e0b', 3, 30, 0);
    cApiRev  := AddCol(pApi, 'review', 'In Review', '#8b5cf6', 3, 40, 0);
    cApiDone := AddCol(pApi, 'done', 'Done', '#10b981', 0, 50, 1);

    cMobBack := AddCol(pMob, 'backlog', 'Backlog', '#64748b', 0, 10, 0);
    cMobTodo := AddCol(pMob, 'todo', 'Ready', '#3b82f6', 5, 20, 0);
    cMobProg := AddCol(pMob, 'in_progress', 'In Progress', '#f59e0b', 3, 30, 0);
    cMobRev  := AddCol(pMob, 'review', 'In Review', '#8b5cf6', 3, 40, 0);
    cMobDone := AddCol(pMob, 'done', 'Done', '#10b981', 0, 50, 1);

    // Sprints
    sSflPrev := DbInsert(
      'INSERT INTO sprints (project_id, name, goal, start_date, end_date, status) VALUES (?, ?, ?, ?, ?, ?)',
      [LynInt(pSfl), LynStr('Sprint 13 · Foundations'), LynStr('Ship auth, migrations, and dark theme'), LynStr(KanbanDateOffset(-21)), LynStr(KanbanDateOffset(-8)), LynStr('completed')]
    );
    sSflAct := DbInsert(
      'INSERT INTO sprints (project_id, name, goal, start_date, end_date, status) VALUES (?, ?, ?, ?, ?, ?)',
      [LynInt(pSfl), LynStr('Sprint 14 · Drag-and-Drop v1'), LynStr('Zero-JS Kanban DnD, live WIP limits & attachment uploads'), LynStr(KanbanDateOffset(-7)), LynStr(KanbanDateOffset(6)), LynStr('active')]
    );
    sSflNext := DbInsert(
      'INSERT INTO sprints (project_id, name, goal, start_date, end_date, status) VALUES (?, ?, ?, ?, ?, ?)',
      [LynInt(pSfl), LynStr('Sprint 15 · Enterprise Scale'), LynStr('S3 presigned uploads, OAuth SSO & custom workflows'), LynStr(KanbanDateOffset(7)), LynStr(KanbanDateOffset(20)), LynStr('planned')]
    );
    sApiAct := DbInsert(
      'INSERT INTO sprints (project_id, name, goal, start_date, end_date, status) VALUES (?, ?, ?, ?, ?, ?)',
      [LynInt(pApi), LynStr('Edge Sprint 4 · Mercure Push'), LynStr('Sub-50ms realtime fan-out on Redis + Mercure'), LynStr(KanbanDateOffset(-5)), LynStr(KanbanDateOffset(8)), LynStr('active')]
    );
    sMobAct := DbInsert(
      'INSERT INTO sprints (project_id, name, goal, start_date, end_date, status) VALUES (?, ?, ?, ?, ?, ?)',
      [LynInt(pMob), LynStr('Mobile Sprint 2 · Triage UI'), LynStr('Quick swipe actions & push digest'), LynStr(KanbanDateOffset(-4)), LynStr(KanbanDateOffset(9)), LynStr('active')]
    );

    // SFL Tasks (16)
    AddTask(pSfl, cSflBack, 0, 'SFL-101', 'Custom column color & WIP alert thresholds', 'Allow project leads to customize column colors and configure soft vs hard WIP warnings.', 'medium', 'feature', 5, 0, uMaya, KanbanDateOffset(10), 'ux,kanban', 10, '[{"text":"Design color palette picker","done":true},{"text":"Persist WIP threshold rule","done":false}]');
    AddTask(pSfl, cSflBack, sSflNext, 'SFL-102', 'SAML / OIDC workspace SSO provisioning', 'Support Okta and Microsoft Entra ID group mapping via Lyn OAuth PKCE.', 'high', 'feature', 8, 0, uMaya, KanbanDateOffset(14), 'auth,enterprise', 20, '[{"text":"Configure PKCE S256 verifier","done":true},{"text":"Map group claims to roles","done":false}]');
    AddTask(pSfl, cSflBack, 0, 'SFL-103', 'Keyboard shortcuts cheat sheet modal', 'Press ? to show quick navigation & card triage shortcuts.', 'low', 'chore', 2, 0, uAisha, KanbanDateOffset(12), 'ux,a11y', 30, '[]');

    t104 := AddTask(pSfl, cSflTodo, sSflAct, 'SFL-104', 'Live attachment progress bar in task drawer', 'Stream multipart upload percentages and file attachment downloads directly inside the slide-over drawer.', 'high', 'feature', 5, uLucas, uMaya, KanbanDateOffset(2), 'uploads,frontend', 10, '[{"text":"Add UploadedFile validation","done":true},{"text":"Render live progress bar","done":true},{"text":"Add download route","done":false}]');
    AddTask(pSfl, cSflTodo, sSflAct, 'SFL-105', 'Fix duplicate history step on double-click filter', 'Ensure clicking an already active priority chip replaces instead of pushing duplicate URL.', 'urgent', 'bug', 3, uAisha, uRafael, KanbanDateOffset(1), 'routing,bugfix', 20, '[{"text":"Reproduce in Chrome","done":true},{"text":"Add regression test","done":false}]');
    AddTask(pSfl, cSflTodo, sSflAct, 'SFL-106', 'Scheduled overdue task digest via Mailer', 'Send daily 08:30 summary email to team leads listing tasks due within 24h.', 'medium', 'chore', 3, 0, uMaya, KanbanDateOffset(4), 'mail,cron', 30, '[]');
    AddTask(pSfl, cSflTodo, sSflAct, 'SFL-107', 'Audit trail filter by actor and action type', 'Let admins filter Insights activity stream by task moves, uploads, and sprint completions.', 'low', 'feature', 3, uRafael, uJordan, KanbanDateOffset(5), 'analytics', 40, '[]');

    t108 := AddTask(pSfl, cSflProg, sSflAct, 'SFL-108', 'Cross-column & vertical drag-and-drop reordering', 'HTML5 draggable cards with drop insertion indicators and atomic SQLite position re-indexing.', 'urgent', 'feature', 8, uLucas, uMaya, KanbanDateOffset(1), 'kanban,core', 10, '[{"text":"Column drop targets","done":true},{"text":"Card-over-card insertion line","done":true},{"text":"Atomic DB transaction re-index","done":true},{"text":"Browser E2E drag test","done":false}]');
    t109 := AddTask(pSfl, cSflProg, sSflAct, 'SFL-109', 'Prevent SQLite busy lock under concurrent drags', 'Use BEGIN IMMEDIATE transaction + WAL mode when multiple users reorder cards simultaneously.', 'high', 'bug', 5, uJordan, uNadia, KanbanDateOffset(-1), 'database,perf', 20, '[{"text":"Benchmark 32 concurrent workers","done":true},{"text":"Verify 0 lock errors","done":false}]');
    AddTask(pSfl, cSflProg, sSflAct, 'SFL-110', 'Dark mode token contrast audit (WCAG AA)', 'Verify badges, drop highlights, and priority indicators exceed 4.5:1 contrast in dark theme.', 'medium', 'chore', 3, uAisha, uAisha, KanbanDateOffset(3), 'design,a11y', 30, '[{"text":"Check card surfaces","done":true},{"text":"Tune amber WIP badge","done":false}]');

    t111 := AddTask(pSfl, cSflRev, sSflAct, 'SFL-111', 'Sprint capacity auto-balancer background job', 'Queue handler that assigns unassigned tasks to the least-utilized engineer with live progress.', 'high', 'feature', 5, uJordan, uMaya, KanbanDateOffset(2), 'queue,planning', 10, '[{"text":"Write balancing algorithm","done":true},{"text":"Stream job progress to UI","done":true}]');
    AddTask(pSfl, cSflRev, sSflAct, 'SFL-112', 'CSV export job with signed download link', 'Generate RFC 4180 CSV in background queue and store on local storage disk.', 'medium', 'feature', 3, uNadia, uMaya, KanbanDateOffset(3), 'export,storage', 20, '[{"text":"CSV builder","done":true},{"text":"Download endpoint","done":true}]');

    AddTask(pSfl, cSflDone, sSflAct, 'SFL-113', 'Zero-JS reactive page title & dark theme tokens', 'Update tab title with active filter and swap dark CSS tokens cleanly.', 'medium', 'feature', 3, uAisha, uMaya, KanbanDateOffset(-2), 'core,ui', 10, '[{"text":"Title binding","done":true},{"text":"Theme-color meta tag","done":true}]');
    t114 := AddTask(pSfl, cSflDone, sSflAct, 'SFL-114', 'Native Free Pascal compiler & RPC auto-await', 'Compile .lynpa directly into a single native FPC server binary with fine-grained JS islands.', 'high', 'spike', 5, uJordan, uMaya, KanbanDateOffset(-3), 'compiler', 20, '[{"text":"Pascal JSX transpiler","done":true},{"text":"Auto-awaited @Rpc calls","done":true}]');
    AddTask(pSfl, cSflDone, sSflPrev, 'SFL-115', 'Subtask checklist & threaded comments', 'Add inline checklists and live-synced task discussion inside the drawer.', 'medium', 'feature', 5, uLucas, uAisha, KanbanDateOffset(-9), 'collaboration', 30, '[{"text":"Checklist schema","done":true},{"text":"Live comments feed","done":true}]');
    AddTask(pSfl, cSflDone, sSflPrev, 'SFL-116', 'End-to-end verification & native binary checks', 'Automated SSR, upload, RPC, and hydrated DOM regression checks.', 'high', 'chore', 5, uRafael, uMaya, KanbanDateOffset(-8), 'testing,ci', 40, '[{"text":"HTTP & RPC assertions","done":true},{"text":"Headless DOM clicks","done":true}]');

    // API Tasks (6)
    AddTask(pApi, cApiBack, 0, 'API-201', 'Rate-limit burst headers (X-RateLimit-Remaining)', 'Expose remaining quota and reset epoch on all public REST endpoints.', 'medium', 'feature', 3, 0, uJordan, KanbanDateOffset(8), 'api,security', 10, '[]');
    AddTask(pApi, cApiTodo, sApiAct, 'API-202', 'Redis Pub/Sub transport soak test at 10k msg/s', 'Verify zero dropped cursor events under sustained Redis ZADD + PUBLISH load.', 'high', 'spike', 5, uNadia, uJordan, KanbanDateOffset(3), 'redis,realtime', 10, '[{"text":"Write load generator","done":true},{"text":"Capture p99 latency","done":false}]');
    t203 := AddTask(pApi, cApiProg, sApiAct, 'API-203', 'Mercure private topic JWT key rotation', 'Support dual verification keys during zero-downtime JWT secret rotation.', 'urgent', 'feature', 5, uJordan, uMaya, KanbanDateOffset(1), 'mercure,security', 10, '[{"text":"Sign subscriber JWT","done":true},{"text":"Rotate key safely","done":false}]');
    AddTask(pApi, cApiRev, sApiAct, 'API-204', 'AWS SigV4 presigned PUT upload verification', 'Validate Content-Length & expiry on direct-to-R2 presigned URLs.', 'high', 'feature', 5, uNadia, uJordan, KanbanDateOffset(2), 's3,storage', 10, '[]');
    AddTask(pApi, cApiDone, sApiAct, 'API-205', 'Native SSE stream mode on /_lyn/live?stream=1', 'Return text/event-stream with Last-Event-ID cursor resumption.', 'medium', 'feature', 3, uJordan, uMaya, KanbanDateOffset(-1), 'sse,realtime', 10, '[]');
    AddTask(pApi, cApiDone, sApiAct, 'API-206', 'OAuth 2.0 PKCE S256 for GitHub & Google', 'Stateless signed state cookie + private GitHub email fallback.', 'high', 'feature', 5, uLucas, uMaya, KanbanDateOffset(-2), 'oauth,auth', 20, '[]');

    // MOB Tasks (4)
    AddTask(pMob, cMobTodo, sMobAct, 'MOB-301', 'Touch-friendly quick move buttons on mobile cards', 'Allow single-tap column transitions alongside desktop drag-and-drop.', 'high', 'feature', 3, uAisha, uMaya, KanbanDateOffset(4), 'mobile,ux', 10, '[]');
    AddTask(pMob, cMobProg, sMobAct, 'MOB-302', 'Compact sprint burn widget for small viewports', 'Collapse KPI strip cleanly into a 2x2 grid below 720px.', 'medium', 'feature', 3, uAisha, uAisha, KanbanDateOffset(2), 'responsive', 10, '[]');
    AddTask(pMob, cMobRev, sMobAct, 'MOB-303', 'PWA manifest & theme-color sync', 'Match dynamic light/dark theme-color meta tag on iOS & Android.', 'low', 'chore', 2, uLucas, uAisha, KanbanDateOffset(5), 'pwa', 10, '[]');
    AddTask(pMob, cMobDone, sMobAct, 'MOB-304', 'Offline empty-state banner', 'Surface clear retry button when API hits network error.', 'medium', 'bug', 2, uRafael, uAisha, KanbanDateOffset(-1), 'offline', 10, '[]');

    // Comments
    AddComment(t108, uLucas, 'Drag-and-drop works smoothly with zero custom JavaScript files — Lyn Pascal compiles onDragStart/onDragOver/onDrop straight from .lynpa!', 6);
    AddComment(t108, uMaya, 'Awesome! Make sure dropping between two cards re-indexes positions inside a single SQLite transaction.', 5);
    AddComment(t109, uJordan, 'Verified WAL + BEGIN IMMEDIATE under 32-connection bursts — zero lock timeouts.', 4);
    AddComment(t104, uAisha, 'Multipart attachments stream cleanly to local storage and expose direct download links.', 3);

    // Sample Attachment
    SpecMd := '# SprintFlow Attachment Spec' + #10 + 'Uploaded via Lyn Pascal storage engine.' + #10 + 'Supports PNG, JPG, PDF, CSV, JSON, MD, TXT, and ZIP.' + #10;
    LynStoragePut('tasks/' + IntToStr(t104) + '/upload-spec.md', SpecMd);
    DbExec(
      'INSERT INTO task_attachments (task_id, user_id, file_name, storage_path, mime_type, size_bytes, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      [LynInt(t104), LynInt(uLucas), LynStr('upload-spec.md'), LynStr('tasks/' + IntToStr(t104) + '/upload-spec.md'), LynStr('text/markdown; charset=utf-8'), LynInt(Length(SpecMd)), LynInt(NowTs - 7200)]
    );

    // Sprint Burndown Snapshots
    DbExec(
      'INSERT INTO sprint_snapshots (project_id, sprint_id, snapshot_date, remaining_pts, completed_pts, total_pts, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      [LynInt(pSfl), LynInt(sSflAct), LynStr(KanbanDateOffset(-6)), LynInt(58), LynInt(10), LynInt(68), LynInt(NowTs - 86400 * 6)]
    );
    DbExec(
      'INSERT INTO sprint_snapshots (project_id, sprint_id, snapshot_date, remaining_pts, completed_pts, total_pts, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      [LynInt(pSfl), LynInt(sSflAct), LynStr(KanbanDateOffset(-3)), LynInt(53), LynInt(15), LynInt(68), LynInt(NowTs - 86400 * 3)]
    );
    DbExec(
      'INSERT INTO sprint_snapshots (project_id, sprint_id, snapshot_date, remaining_pts, completed_pts, total_pts, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)',
      [LynInt(pSfl), LynInt(sSflAct), LynStr(KanbanDateOffset(-1)), LynInt(50), LynInt(18), LynInt(68), LynInt(NowTs - 86400)]
    );

    // Initial activity feed
    AddAct(pSfl, t108, 'Lucas Meyer', 'moved_task', 'Moved SFL-108 (Cross-column & vertical drag-and-drop reordering) in In Progress', 150);
    AddAct(pSfl, t111, 'Jordan Cruz', 'moved_task', 'Moved SFL-111 (Sprint capacity auto-balancer background job) in In Review', 120);
    AddAct(pSfl, t114, 'Jordan Cruz', 'moved_task', 'Completed SFL-114 (Native Free Pascal compiler & RPC auto-await)', 90);
    AddAct(pApi, t203, 'Jordan Cruz', 'created_task', 'Created API-203 (Mercure private topic JWT key rotation)', 60);

    LynDbInstance.CommitTx;
  except
    LynDbInstance.RollbackTx;
    raise;
  end;
end;

procedure RegisterPermissionsAndGates;
begin
  // Granular RBAC permissions
  LynPermRegister('tasks.create', 'Create Tasks', 'Tasks');
  LynPermRegister('tasks.edit', 'Edit & Move Tasks', 'Tasks');
  LynPermRegister('tasks.delete', 'Delete Tasks', 'Tasks');
  LynPermRegister('board.manage_columns', 'Manage Board Columns & WIP', 'Board');
  LynPermRegister('insights.view', 'View Sprint Insights', 'Insights');
  LynPermRegister('insights.export_csv', 'Export Project CSV', 'Insights');
  LynPermRegister('insights.run_cron', 'Trigger Scheduled Cron Tasks', 'Insights');
  LynPermRegister('users.manage', 'Manage Workspace Users', 'Users');
  LynPermRegister('admin.access', 'Access Admin Console', 'Admin');

  // Role grants
  LynPermGrantRole('admin', '*');

  LynPermGrantRole('lead', 'tasks.create');
  LynPermGrantRole('lead', 'tasks.edit');
  LynPermGrantRole('lead', 'tasks.delete');
  LynPermGrantRole('lead', 'board.manage_columns');
  LynPermGrantRole('lead', 'insights.view');
  LynPermGrantRole('lead', 'insights.export_csv');
  LynPermGrantRole('lead', 'insights.run_cron');
  LynPermGrantRole('lead', 'users.manage');

  LynPermGrantRole('member', 'tasks.create');
  LynPermGrantRole('member', 'tasks.edit');
  LynPermGrantRole('member', 'insights.view');
  LynPermGrantRole('member', 'insights.export_csv');

  LynPermGrantRole('viewer', 'insights.view');

  // Authorization gates
  LynGateDefine('manage_board', @GateManageBoard);
  LynGateDefine('admin_workspace', @GateAdminWorkspace);
end;

procedure RegisterJobsAndSchedules;
begin
  LynQueueRegister('auto_balance_sprint', @HandleAutoBalanceJob);
  LynQueueRegister('export_project_csv', @HandleExportCsvJob);
  LynQueueRegister('cleanup_completed', @HandleCleanupJob);

  LynScheduleAdd('prune-live-events', '0 * * * *', @CronPruneLive);
  LynScheduleAdd('overdue-task-audit', '30 8 * * 1-5', @CronOverdueAudit);
  LynScheduleAdd('sprint-snapshot', '0 18 * * 1-5', @CronSprintSnapshot);
end;

procedure BootstrapInit;
begin
  CreateSchema;
  SeedIfEmpty;
  RegisterPermissionsAndGates;
  RegisterJobsAndSchedules;
end;

end.
