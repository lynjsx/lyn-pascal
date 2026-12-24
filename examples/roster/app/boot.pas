unit boot;

{$mode objfpc}{$H+}

interface

procedure BootstrapInit;

implementation

uses
  SysUtils, lyn_types, lyn_html, lyn_db, lyn_auth, lyn_batteries, roster_scheduler;

function GateManageRoster(const User, Resource: TLynVal): Boolean;
var
  Role: AnsiString;
begin
  if User.Kind <> lvObj then Exit(False);
  Role := LowerCase(User.GetStr('role', ''));
  Result := (Role = 'manager') or (Role = 'lead') or (Role = 'admin');
end;

function GateAdminStaff(const User, Resource: TLynVal): Boolean;
var
  Role: AnsiString;
begin
  if User.Kind <> lvObj then Exit(False);
  Role := LowerCase(User.GetStr('role', ''));
  Result := (Role = 'manager') or (Role = 'admin');
end;

procedure BootstrapInit;
begin
  // 1. Initialize SQLite tables & idempotent demo dataset
  roster_init_schema_and_seed;

  // 2. Register granular RBAC permissions & role grants
  LynPermRegister('roster.view', 'View Weekly Roster', 'Roster');
  LynPermRegister('roster.manage', 'Create, Edit & Publish Shifts', 'Roster');
  LynPermRegister('staff.admin', 'Manage Staff Profiles & Rates', 'People');
  LynPermRegister('requests.approve', 'Approve Swaps & Time-Off', 'Operations');
  LynPermRegister('payroll.export', 'Export Payroll CSV & Budgets', 'Finance');
  LynPermRegister('jobs.run', 'Run Auto-Schedule & Queue Workers', 'Queue');
  LynPermRegister('admin.access', 'Access Lyn Admin Console', 'System');

  LynPermGrantRole('staff', 'roster.view');

  LynPermGrantRole('lead', 'roster.view');
  LynPermGrantRole('lead', 'roster.manage');
  LynPermGrantRole('lead', 'requests.approve');
  LynPermGrantRole('lead', 'payroll.export');
  LynPermGrantRole('lead', 'jobs.run');

  LynPermGrantRole('manager', 'roster.view');
  LynPermGrantRole('manager', 'roster.manage');
  LynPermGrantRole('manager', 'staff.admin');
  LynPermGrantRole('manager', 'requests.approve');
  LynPermGrantRole('manager', 'payroll.export');
  LynPermGrantRole('manager', 'jobs.run');
  LynPermGrantRole('manager', 'admin.access');

  // 3. Register authorization gates & SSR permission checker
  LynGateDefine('manage_roster', @GateManageRoster);
  LynGateDefine('admin_staff', @GateAdminStaff);
  GLynPermissionChecker := @is_allowed;

  // 4. Register durable background Queue handlers
  LynQueueRegister('auto_schedule_week', @roster_run_auto_schedule_job);
  LynQueueRegister('export_payroll_csv', @roster_run_payroll_export_job);
end;

end.
