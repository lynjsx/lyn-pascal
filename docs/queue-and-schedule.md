# Jobs and the schedule

## Jobs

Work that takes long is put into the database and done by another process:

```pascal
// app/boot.pas
unit boot;
{$mode objfpc}{$H+}
interface
procedure BootstrapInit;
implementation
uses SysUtils, lyn_db, lyn_types, lyn_batteries;

function ExportNumbers(JobId: Int64; const Payload: TLynVal): TLynVal;
var
  i, rows: Integer;
  text: AnsiString;
begin
  rows := Payload.GetInt('rows');
  text := '';
  for i := 1 to rows do
  begin
    text := text + IntToStr(i) + LineEnding;
    if i mod 50 = 0 then LynQueueUpdateProgress(JobId, i * 100 div rows, 'Row ' + IntToStr(i));
  end;
  LynStoragePut('exports/' + IntToStr(JobId) + '.txt', text);
  Result := LynObj(['rows', rows]);
end;

procedure BootstrapInit;
begin
  LynQueueRegister('numbers.export', @ExportNumbers);
  DbExec('CREATE TABLE IF NOT EXISTS drafts (id INTEGER PRIMARY KEY, updated_at TEXT NOT NULL)');
end;
end.
```

```pascal
// ui/pages/Export.lynpa
// @Page('/export')
function ExportPage(props: TLynVal): TLynNode;
var
  id: TLynVal;
begin
  id := state(0);
  Result := (
    <main>
      <button onClick={procedure begin id := start_export(200); end}>Export</button>
      <p>Job {id}</p>
    </main>
  );
end;

// @Rpc
// @Auth
function start_export(rows: Integer): Int64;
begin
  if (rows < 1) or (rows > 10000) then LynThrow(422, 'Between 1 and 10000 rows.');
  Result := LynQueueDispatch('numbers.export', LynObj(['rows', rows]), LynAuthId.AsStr);
end;

// @Rpc
// @Auth
function export_state(id: Int64): TLynVal;
begin
  if not LynQueueOwnsJob(id, LynAuthId.AsStr) then LynThrow(404, 'There is no such job.');
  Result := LynQueueProgress(id);
end;
```

```bash
lynpa queue:work my-app         # does jobs until you stop it
lynpa queue:work my-app --once  # only those that are there
```

The built server does the same: `./dist/server queue:work`. Keep it running with whatever starts your server. Two of them don't do the same job twice. A job that raises an error isn't tried again by itself: it is kept with status `failed`, and its text is in the log; [Lyn Studio](studio.md) can start it again, and so can `LynQueueRetry(id)`. A job whose worker ended in the middle of it is begun again by the next worker, up to three times in all.

### Show how far it is

Every step is also published on the channel `'job:' + id`: on a page that shows only this job, `live('job:' + str(id), LynQueueProgress(id))` follows it (see [live()](live.md)). It has `status` (`pending`, `running`, `completed`, `failed`), `progress`, `message` and `result`. Check with `LynQueueOwnsJob` before you make such a page.

## The schedule

```pascal
// ui/Cleanup.lynpa
// @Schedule('*/5 * * * *')
procedure clean_drafts;
begin
  DbExec('DELETE FROM drafts WHERE updated_at < datetime(''now'', ''-7 days'')');
end;
```

The five fields are minute, hour, day of the month, month and day of the week (0 or 7 is Sunday), with `*`, `1,2`, `1-5` and `*/5`, in the time zone of the computer. Something has to ask once a minute:

```text
* * * * * /srv/app/dist/server schedule:run
```

`LynScheduleAdd(name, '0 2 * * *', @Something)` in `boot.pas` does the same as the line above the procedure.
