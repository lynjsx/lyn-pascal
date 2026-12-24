unit boot;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Math, DateUtils, lyn_types, lyn_db, lyn_auth, lyn_crypto;

procedure BootstrapInit;

implementation

function Round2(V: Double): Double;
var
  Scale: Double;
begin
  Scale := 100.0;
  Result := Round(V * Scale) / Scale;
end;

function BuildInitialLoan1ScheduleJson(out TotalPayable, RemainingBal, MonthlyPmt, TotalInt, ProcFee, NetProc: Double): AnsiString;
var
  Principal, AnnualRate, R, Factor, Remaining, IntPortion, PrinPortion, RowTotal: Double;
  Months, I: Integer;
  Rows, Row: TLynVal;
  BaseDt, DueDt: TDateTime;
begin
  Principal := 30000.0;
  Months := 6;
  AnnualRate := 0.12;
  ProcFee := Round2(Principal * 0.02);
  NetProc := Round2(Principal - ProcFee);
  R := AnnualRate / 12.0;
  Factor := Power(1.0 + R, Months);
  MonthlyPmt := Round2((Principal * R * Factor) / (Factor - 1.0));
  TotalInt := Round2(MonthlyPmt * Months - Principal);
  TotalPayable := Round2(Principal + TotalInt);

  Rows := LynArr;
  Remaining := Principal;
  BaseDt := EncodeDate(2026, 9, 1);
  RemainingBal := TotalPayable;

  for I := 1 to Months do
  begin
    DueDt := IncMonth(BaseDt, I);
    IntPortion := Round2(Remaining * R);
    if I = Months then
      PrinPortion := Round2(Remaining)
    else
      PrinPortion := Round2(MonthlyPmt - IntPortion);
    RowTotal := Round2(PrinPortion + IntPortion);
    Remaining := Max(0.0, Round2(Remaining - PrinPortion));

    Row := LynObj([
      LynStr('installment'), LynInt(I),
      LynStr('dueDate'), LynStr(FormatDateTime('yyyy-mm-dd', DueDt)),
      LynStr('principal'), LynFloat(PrinPortion),
      LynStr('interest'), LynFloat(IntPortion),
      LynStr('total'), LynFloat(RowTotal),
      LynStr('balanceAfter'), LynFloat(Remaining),
      LynStr('paid'), LynBool(I <= 2),
      LynStr('paidAt'), LynNull
    ]);
    if I = 1 then
    begin
      Row['paidAt'] := LynStr('2026-10-01T10:15:00.000Z');
      RemainingBal := Round2(RemainingBal - RowTotal);
    end
    else if I = 2 then
    begin
      Row['paidAt'] := LynStr('2026-11-01T10:15:00.000Z');
      RemainingBal := Round2(RemainingBal - RowTotal);
    end;
    Rows.Push(Row);
  end;

  Result := Rows.ToJson;
end;

procedure RegisterCoopPermissions;
begin
  LynPermRegister('coop.dashboard', 'View Cooperative Dashboard', 'Member');
  LynPermRegister('coop.savings.view', 'View Savings & Balances', 'Savings');
  LynPermRegister('coop.savings.deposit', 'Deposit to Savings / CBU', 'Savings');
  LynPermRegister('coop.savings.withdraw', 'Withdraw from Savings', 'Savings');
  LynPermRegister('coop.savings.dividends', 'Post Interest & Dividends', 'Treasury');
  LynPermRegister('coop.loans.apply', 'Apply for Member Loans', 'Loans');
  LynPermRegister('coop.loans.review', 'Staff Loan Review', 'Loans');
  LynPermRegister('coop.loans.board_vote', 'Board Loan Voting', 'Governance');
  LynPermRegister('coop.loans.disburse', 'Disburse Approved Loans', 'Treasury');
  LynPermRegister('coop.loans.config', 'Configure Loan Products', 'Loans');
  LynPermRegister('coop.store.shop', 'Shop at Coop Mart', 'Store');
  LynPermRegister('coop.store.fulfill', 'Fulfill Store Orders', 'Store');
  LynPermRegister('coop.store.inventory', 'Manage Store Inventory', 'Store');
  LynPermRegister('coop.petty_cash.view', 'View Petty Cash Fund', 'Treasury');
  LynPermRegister('coop.petty_cash.manage', 'Manage Petty Cash Vouchers', 'Treasury');
  LynPermRegister('coop.board.view', 'View Board Resolutions', 'Governance');
  LynPermRegister('coop.board.vote', 'Vote on Board Resolutions', 'Governance');
  LynPermRegister('coop.members.approve', 'Approve New Memberships', 'Governance');
  LynPermRegister('coop.roles.manage', 'Assign Staff & Board Roles', 'Governance');
  LynPermRegister('coop.raffles.manage', 'Manage & Draw Raffles', 'Engagement');
  LynPermRegister('admin.access', 'Access Admin Console', 'System');

  // Member baseline
  LynPermGrantRole('member', 'coop.dashboard');
  LynPermGrantRole('member', 'coop.savings.view');
  LynPermGrantRole('member', 'coop.savings.deposit');
  LynPermGrantRole('member', 'coop.savings.withdraw');
  LynPermGrantRole('member', 'coop.loans.apply');
  LynPermGrantRole('member', 'coop.store.shop');
  LynPermGrantRole('member', 'coop.board.view');

  // Staff / Loan Officer / Store Clerk / Accountant / Manager
  LynPermGrantRole('loan_officer', 'coop.dashboard');
  LynPermGrantRole('loan_officer', 'coop.savings.view');
  LynPermGrantRole('loan_officer', 'coop.savings.deposit');
  LynPermGrantRole('loan_officer', 'coop.savings.dividends');
  LynPermGrantRole('loan_officer', 'coop.loans.apply');
  LynPermGrantRole('loan_officer', 'coop.loans.review');
  LynPermGrantRole('loan_officer', 'coop.loans.disburse');
  LynPermGrantRole('loan_officer', 'coop.loans.config');
  LynPermGrantRole('loan_officer', 'coop.members.approve');
  LynPermGrantRole('loan_officer', 'coop.petty_cash.view');
  LynPermGrantRole('loan_officer', 'coop.petty_cash.manage');
  LynPermGrantRole('loan_officer', 'coop.raffles.manage');

  LynPermGrantRole('store_clerk', 'coop.dashboard');
  LynPermGrantRole('store_clerk', 'coop.store.shop');
  LynPermGrantRole('store_clerk', 'coop.store.fulfill');
  LynPermGrantRole('store_clerk', 'coop.store.inventory');
  LynPermGrantRole('store_clerk', 'coop.petty_cash.view');
  LynPermGrantRole('store_clerk', 'coop.petty_cash.manage');
  LynPermGrantRole('store_clerk', 'coop.members.approve');
  LynPermGrantRole('store_clerk', 'coop.raffles.manage');

  LynPermGrantRole('accountant', 'coop.dashboard');
  LynPermGrantRole('accountant', 'coop.savings.view');
  LynPermGrantRole('accountant', 'coop.savings.dividends');
  LynPermGrantRole('accountant', 'coop.loans.review');
  LynPermGrantRole('accountant', 'coop.loans.disburse');
  LynPermGrantRole('accountant', 'coop.petty_cash.view');
  LynPermGrantRole('accountant', 'coop.petty_cash.manage');
  LynPermGrantRole('accountant', 'coop.members.approve');
  LynPermGrantRole('accountant', 'admin.access');

  LynPermGrantRole('manager', 'coop.dashboard');
  LynPermGrantRole('manager', 'coop.savings.dividends');
  LynPermGrantRole('manager', 'coop.loans.review');
  LynPermGrantRole('manager', 'coop.loans.disburse');
  LynPermGrantRole('manager', 'coop.loans.config');
  LynPermGrantRole('manager', 'coop.store.fulfill');
  LynPermGrantRole('manager', 'coop.store.inventory');
  LynPermGrantRole('manager', 'coop.petty_cash.manage');
  LynPermGrantRole('manager', 'coop.members.approve');
  LynPermGrantRole('manager', 'coop.roles.manage');
  LynPermGrantRole('manager', 'coop.raffles.manage');
  LynPermGrantRole('manager', 'admin.access');

  // Board Directors & Chairs
  LynPermGrantRole('director', 'coop.dashboard');
  LynPermGrantRole('director', 'coop.savings.view');
  LynPermGrantRole('director', 'coop.savings.deposit');
  LynPermGrantRole('director', 'coop.savings.withdraw');
  LynPermGrantRole('director', 'coop.savings.dividends');
  LynPermGrantRole('director', 'coop.loans.apply');
  LynPermGrantRole('director', 'coop.loans.review');
  LynPermGrantRole('director', 'coop.loans.board_vote');
  LynPermGrantRole('director', 'coop.loans.disburse');
  LynPermGrantRole('director', 'coop.loans.config');
  LynPermGrantRole('director', 'coop.store.shop');
  LynPermGrantRole('director', 'coop.store.fulfill');
  LynPermGrantRole('director', 'coop.store.inventory');
  LynPermGrantRole('director', 'coop.petty_cash.view');
  LynPermGrantRole('director', 'coop.petty_cash.manage');
  LynPermGrantRole('director', 'coop.board.view');
  LynPermGrantRole('director', 'coop.board.vote');
  LynPermGrantRole('director', 'coop.members.approve');
  LynPermGrantRole('director', 'coop.roles.manage');
  LynPermGrantRole('director', 'coop.raffles.manage');
  LynPermGrantRole('director', 'admin.access');
end;

procedure CreateSchema;
begin
  DbExec(
    'CREATE TABLE IF NOT EXISTS coop_state (' +
    '  key TEXT PRIMARY KEY,' +
    '  value TEXT NOT NULL' +
    ')'
  );

  DbExec(
    'CREATE TABLE IF NOT EXISTS members (' +
    '  id INTEGER PRIMARY KEY AUTOINCREMENT,' +
    '  member_code TEXT UNIQUE NOT NULL,' +
    '  name TEXT NOT NULL,' +
    '  email TEXT UNIQUE NOT NULL,' +
    '  password_hash TEXT NOT NULL,' +
    '  phone TEXT DEFAULT '''',' +
    '  department TEXT DEFAULT '''',' +
    '  address TEXT DEFAULT '''',' +
    '  status TEXT NOT NULL DEFAULT ''pending'',' +
    '  is_employee INTEGER NOT NULL DEFAULT 0,' +
    '  staff_role TEXT NOT NULL DEFAULT ''none'',' +
    '  monthly_salary REAL NOT NULL DEFAULT 0,' +
    '  is_director INTEGER NOT NULL DEFAULT 0,' +
    '  board_role TEXT NOT NULL DEFAULT ''none'',' +
    '  share_capital REAL NOT NULL DEFAULT 0,' +
    '  regular_savings REAL NOT NULL DEFAULT 0,' +
    '  time_deposit REAL NOT NULL DEFAULT 0,' +
    '  reward_points INTEGER NOT NULL DEFAULT 0,' +
    '  pledged_share_capital REAL NOT NULL DEFAULT 0,' +
    '  created_at TEXT NOT NULL,' +
    '  approved_by TEXT,' +
    '  approved_at TEXT' +
    ')'
  );

  DbExec(
    'CREATE TABLE IF NOT EXISTS loan_configs (' +
    '  id INTEGER PRIMARY KEY AUTOINCREMENT,' +
    '  code TEXT NOT NULL,' +
    '  name TEXT NOT NULL,' +
    '  description TEXT DEFAULT '''',' +
    '  interest_rate_annual REAL NOT NULL DEFAULT 12,' +
    '  interest_method TEXT NOT NULL DEFAULT ''diminishing'',' +
    '  min_amount REAL NOT NULL DEFAULT 5000,' +
    '  max_amount REAL NOT NULL DEFAULT 100000,' +
    '  min_term_months INTEGER NOT NULL DEFAULT 3,' +
    '  max_term_months INTEGER NOT NULL DEFAULT 24,' +
    '  processing_fee_pct REAL NOT NULL DEFAULT 1,' +
    '  required_co_makers INTEGER NOT NULL DEFAULT 1,' +
    '  min_share_capital_ratio REAL NOT NULL DEFAULT 0.2,' +
    '  board_approval_above REAL NOT NULL DEFAULT 50000,' +
    '  is_appliance INTEGER NOT NULL DEFAULT 0,' +
    '  active INTEGER NOT NULL DEFAULT 1' +
    ')'
  );

  DbExec(
    'CREATE TABLE IF NOT EXISTS loans (' +
    '  id INTEGER PRIMARY KEY AUTOINCREMENT,' +
    '  loan_number TEXT UNIQUE NOT NULL,' +
    '  member_id INTEGER NOT NULL,' +
    '  member_name TEXT NOT NULL,' +
    '  config_id INTEGER NOT NULL,' +
    '  config_code TEXT NOT NULL,' +
    '  config_name TEXT NOT NULL,' +
    '  is_appliance INTEGER NOT NULL DEFAULT 0,' +
    '  appliance_product_id INTEGER,' +
    '  appliance_name TEXT,' +
    '  order_id INTEGER,' +
    '  cash_price REAL NOT NULL DEFAULT 0,' +
    '  down_payment REAL NOT NULL DEFAULT 0,' +
    '  principal REAL NOT NULL DEFAULT 0,' +
    '  term_months INTEGER NOT NULL DEFAULT 12,' +
    '  interest_rate_annual REAL NOT NULL DEFAULT 12,' +
    '  interest_method TEXT NOT NULL DEFAULT ''diminishing'',' +
    '  processing_fee REAL NOT NULL DEFAULT 0,' +
    '  net_proceeds REAL NOT NULL DEFAULT 0,' +
    '  monthly_payment REAL NOT NULL DEFAULT 0,' +
    '  total_interest REAL NOT NULL DEFAULT 0,' +
    '  total_payable REAL NOT NULL DEFAULT 0,' +
    '  remaining_balance REAL NOT NULL DEFAULT 0,' +
    '  purpose TEXT DEFAULT '''',' +
    '  status TEXT NOT NULL DEFAULT ''pending_staff'',' +
    '  delivery_status TEXT,' +
    '  staff_reviewed_by TEXT,' +
    '  board_votes_json TEXT NOT NULL DEFAULT ''[]'',' +
    '  rejection_reason TEXT,' +
    '  schedule_json TEXT NOT NULL DEFAULT ''[]'',' +
    '  created_at TEXT NOT NULL,' +
    '  disbursed_at TEXT' +
    ')'
  );

  DbExec(
    'CREATE TABLE IF NOT EXISTS co_maker_requests (' +
    '  id INTEGER PRIMARY KEY AUTOINCREMENT,' +
    '  loan_id INTEGER NOT NULL,' +
    '  loan_number TEXT NOT NULL,' +
    '  borrower_id INTEGER NOT NULL,' +
    '  borrower_name TEXT NOT NULL,' +
    '  co_maker_id INTEGER NOT NULL,' +
    '  co_maker_name TEXT NOT NULL,' +
    '  guaranteed_amount REAL NOT NULL DEFAULT 0,' +
    '  status TEXT NOT NULL DEFAULT ''pending'',' +
    '  note TEXT,' +
    '  responded_at TEXT' +
    ')'
  );

  DbExec(
    'CREATE TABLE IF NOT EXISTS store_products (' +
    '  id INTEGER PRIMARY KEY AUTOINCREMENT,' +
    '  sku TEXT UNIQUE NOT NULL,' +
    '  name TEXT NOT NULL,' +
    '  category TEXT NOT NULL,' +
    '  retail_price REAL NOT NULL DEFAULT 0,' +
    '  member_price REAL NOT NULL DEFAULT 0,' +
    '  stock INTEGER NOT NULL DEFAULT 0,' +
    '  appliance_eligible INTEGER NOT NULL DEFAULT 0,' +
    '  warranty_months INTEGER NOT NULL DEFAULT 0,' +
    '  description TEXT DEFAULT ''''' +
    ')'
  );

  DbExec(
    'CREATE TABLE IF NOT EXISTS store_orders (' +
    '  id INTEGER PRIMARY KEY AUTOINCREMENT,' +
    '  order_number TEXT UNIQUE NOT NULL,' +
    '  member_id INTEGER NOT NULL,' +
    '  member_name TEXT NOT NULL,' +
    '  items_json TEXT NOT NULL DEFAULT ''[]'',' +
    '  total_amount REAL NOT NULL DEFAULT 0,' +
    '  payment_method TEXT NOT NULL,' +
    '  fulfillment_type TEXT NOT NULL,' +
    '  delivery_address TEXT DEFAULT '''',' +
    '  status TEXT NOT NULL,' +
    '  loan_id INTEGER,' +
    '  created_at TEXT NOT NULL' +
    ')'
  );

  DbExec(
    'CREATE TABLE IF NOT EXISTS petty_cash_vouchers (' +
    '  id INTEGER PRIMARY KEY AUTOINCREMENT,' +
    '  voucher_no TEXT UNIQUE NOT NULL,' +
    '  requested_by_id INTEGER NOT NULL,' +
    '  requested_by_name TEXT NOT NULL,' +
    '  payee TEXT NOT NULL,' +
    '  category TEXT NOT NULL,' +
    '  purpose TEXT NOT NULL,' +
    '  amount REAL NOT NULL DEFAULT 0,' +
    '  actual_spent REAL,' +
    '  receipt_ref TEXT DEFAULT ''PENDING'',' +
    '  status TEXT NOT NULL DEFAULT ''requested'',' +
    '  approved_by TEXT,' +
    '  created_at TEXT NOT NULL,' +
    '  updated_at TEXT NOT NULL' +
    ')'
  );

  DbExec(
    'CREATE TABLE IF NOT EXISTS petty_cash_replenishments (' +
    '  id INTEGER PRIMARY KEY AUTOINCREMENT,' +
    '  amount REAL NOT NULL DEFAULT 0,' +
    '  by_name TEXT NOT NULL,' +
    '  note TEXT DEFAULT '''',' +
    '  created_at TEXT NOT NULL' +
    ')'
  );

  DbExec(
    'CREATE TABLE IF NOT EXISTS board_resolutions (' +
    '  id INTEGER PRIMARY KEY AUTOINCREMENT,' +
    '  code TEXT UNIQUE NOT NULL,' +
    '  title TEXT NOT NULL,' +
    '  category TEXT NOT NULL,' +
    '  summary TEXT NOT NULL,' +
    '  proposed_by TEXT NOT NULL,' +
    '  status TEXT NOT NULL DEFAULT ''open'',' +
    '  votes_json TEXT NOT NULL DEFAULT ''[]'',' +
    '  created_at TEXT NOT NULL' +
    ')'
  );

  DbExec(
    'CREATE TABLE IF NOT EXISTS raffles (' +
    '  id INTEGER PRIMARY KEY AUTOINCREMENT,' +
    '  title TEXT NOT NULL,' +
    '  description TEXT DEFAULT '''',' +
    '  draw_date TEXT NOT NULL,' +
    '  status TEXT NOT NULL DEFAULT ''open'',' +
    '  prizes_json TEXT NOT NULL DEFAULT ''[]''' +
    ')'
  );

  DbExec(
    'CREATE TABLE IF NOT EXISTS raffle_tickets (' +
    '  id INTEGER PRIMARY KEY AUTOINCREMENT,' +
    '  raffle_id INTEGER NOT NULL,' +
    '  ticket_no TEXT UNIQUE NOT NULL,' +
    '  member_id INTEGER NOT NULL,' +
    '  member_name TEXT NOT NULL,' +
    '  reason TEXT DEFAULT '''',' +
    '  issued_at TEXT NOT NULL' +
    ')'
  );

  DbExec(
    'CREATE TABLE IF NOT EXISTS savings_txns (' +
    '  id INTEGER PRIMARY KEY AUTOINCREMENT,' +
    '  member_id INTEGER NOT NULL,' +
    '  member_name TEXT NOT NULL,' +
    '  account_type TEXT NOT NULL,' +
    '  txn_type TEXT NOT NULL,' +
    '  amount REAL NOT NULL DEFAULT 0,' +
    '  balance_after REAL NOT NULL DEFAULT 0,' +
    '  reference TEXT DEFAULT '''',' +
    '  note TEXT DEFAULT '''',' +
    '  created_at TEXT NOT NULL' +
    ')'
  );

  DbExec(
    'CREATE TABLE IF NOT EXISTS audit_logs (' +
    '  id INTEGER PRIMARY KEY AUTOINCREMENT,' +
    '  actor_name TEXT NOT NULL,' +
    '  action TEXT NOT NULL,' +
    '  target TEXT NOT NULL,' +
    '  detail TEXT NOT NULL,' +
    '  created_at TEXT NOT NULL' +
    ')'
  );
end;

procedure SeedDemoData;
var
  DemoHash, Sched1Json, Votes3Json, Ord1Items, Ord2Items: AnsiString;
  Res1Votes, Res2Votes, Res3Votes, Raf1Prizes, Raf2Prizes: AnsiString;
  TotalPay1, RemBal1, Monthly1, TotalInt1, Fee1, Net1: Double;
  TreasuryObj, PettyMetaObj: TLynVal;
begin
  if DbScalar('SELECT COUNT(*) FROM members').AsInt(0) > 0 then Exit;

  DemoHash := LynHashPassword(LynDemoPassword('coop1234'));

  LynDbInstance.BeginTx;
  try
    // Treasury & Petty Cash metadata
    TreasuryObj := LynObj([
      LynStr('cashOnHand'), LynFloat(420000),
      LynStr('interestEarned'), LynFloat(18450),
      LynStr('feesEarned'), LynFloat(3250),
      LynStr('storeRevenue'), LynFloat(48920),
      LynStr('dividendsPaid'), LynFloat(12400)
    ]);
    PettyMetaObj := LynObj([
      LynStr('fundLimit'), LynFloat(25000),
      LynStr('balance'), LynFloat(18450),
      LynStr('lowThreshold'), LynFloat(5000),
      LynStr('custodianName'), LynStr('Sofia Cruz')
    ]);
    DbExec('INSERT OR REPLACE INTO coop_state (key, value) VALUES (?, ?)', [LynStr('treasury'), LynStr(TreasuryObj.ToJson)]);
    DbExec('INSERT OR REPLACE INTO coop_state (key, value) VALUES (?, ?)', [LynStr('petty_cash'), LynStr(PettyMetaObj.ToJson)]);

    // 7 Demo Members (1..7)
    DbExec(
      'INSERT INTO members (id, member_code, name, email, password_hash, phone, department, address, status, is_employee, staff_role, monthly_salary, is_director, board_role, share_capital, regular_savings, time_deposit, reward_points, pledged_share_capital, created_at, approved_by, approved_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(1), LynStr('COOP-2026-001'), LynStr('Elena Santos'), LynStr('elena@coop.local'), LynStr(DemoHash), LynStr('0917-555-0101'), LynStr('Executive Governance'), LynStr('14 Mabini St, Quezon City'), LynStr('active'), LynInt(0), LynStr('none'), LynFloat(0), LynInt(1), LynStr('chair'), LynFloat(85000), LynFloat(42000), LynFloat(50000), LynInt(420), LynFloat(0), LynStr('2025-01-10T09:00:00.000Z'), LynStr('Founding Assembly'), LynStr('2025-01-10T09:00:00.000Z')]
    );
    DbExec(
      'INSERT INTO members (id, member_code, name, email, password_hash, phone, department, address, status, is_employee, staff_role, monthly_salary, is_director, board_role, share_capital, regular_savings, time_deposit, reward_points, pledged_share_capital, created_at, approved_by, approved_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(2), LynStr('COOP-2026-002'), LynStr('Marco Reyes'), LynStr('marco@coop.local'), LynStr(DemoHash), LynStr('0917-555-0102'), LynStr('Credit & Loans Desk'), LynStr('88 Rizal Ave, Pasig City'), LynStr('active'), LynInt(1), LynStr('loan_officer'), LynFloat(38000), LynInt(0), LynStr('none'), LynFloat(45000), LynFloat(26500), LynFloat(15000), LynInt(210), LynFloat(0), LynStr('2025-02-01T09:00:00.000Z'), LynStr('Elena Santos'), LynStr('2025-02-01T10:00:00.000Z')]
    );
    DbExec(
      'INSERT INTO members (id, member_code, name, email, password_hash, phone, department, address, status, is_employee, staff_role, monthly_salary, is_director, board_role, share_capital, regular_savings, time_deposit, reward_points, pledged_share_capital, created_at, approved_by, approved_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(3), LynStr('COOP-2026-003'), LynStr('Carla Mendoza'), LynStr('carla@coop.local'), LynStr(DemoHash), LynStr('0917-555-0103'), LynStr('Operations'), LynStr('22 Katipunan Rd, Quezon City'), LynStr('active'), LynInt(0), LynStr('none'), LynFloat(0), LynInt(0), LynStr('none'), LynFloat(32000), LynFloat(19800), LynFloat(10000), LynInt(185), LynFloat(0), LynStr('2025-03-14T09:00:00.000Z'), LynStr('Marco Reyes'), LynStr('2025-03-14T11:30:00.000Z')]
    );
    DbExec(
      'INSERT INTO members (id, member_code, name, email, password_hash, phone, department, address, status, is_employee, staff_role, monthly_salary, is_director, board_role, share_capital, regular_savings, time_deposit, reward_points, pledged_share_capital, created_at, approved_by, approved_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(4), LynStr('COOP-2026-004'), LynStr('David Lim'), LynStr('david@coop.local'), LynStr(DemoHash), LynStr('0917-555-0104'), LynStr('Treasury & Audit'), LynStr('5 Ayala Ext, Makati City'), LynStr('active'), LynInt(1), LynStr('accountant'), LynFloat(44000), LynInt(1), LynStr('treasurer'), LynFloat(72000), LynFloat(54000), LynFloat(40000), LynInt(340), LynFloat(0), LynStr('2025-01-15T09:00:00.000Z'), LynStr('Founding Assembly'), LynStr('2025-01-15T09:00:00.000Z')]
    );
    DbExec(
      'INSERT INTO members (id, member_code, name, email, password_hash, phone, department, address, status, is_employee, staff_role, monthly_salary, is_director, board_role, share_capital, regular_savings, time_deposit, reward_points, pledged_share_capital, created_at, approved_by, approved_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(5), LynStr('COOP-2026-005'), LynStr('Sofia Cruz'), LynStr('sofia@coop.local'), LynStr(DemoHash), LynStr('0917-555-0105'), LynStr('Coop Mart & Petty Cash'), LynStr('41 Shaw Blvd, Mandaluyong'), LynStr('active'), LynInt(1), LynStr('store_clerk'), LynFloat(29500), LynInt(0), LynStr('none'), LynFloat(28000), LynFloat(14200), LynFloat(0), LynInt(160), LynFloat(0), LynStr('2025-04-02T09:00:00.000Z'), LynStr('Elena Santos'), LynStr('2025-04-02T12:00:00.000Z')]
    );
    DbExec(
      'INSERT INTO members (id, member_code, name, email, password_hash, phone, department, address, status, is_employee, staff_role, monthly_salary, is_director, board_role, share_capital, regular_savings, time_deposit, reward_points, pledged_share_capital, created_at, approved_by, approved_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(6), LynStr('COOP-2026-006'), LynStr('Ramon Torres'), LynStr('ramon@coop.local'), LynStr(DemoHash), LynStr('0917-555-0106'), LynStr('Engineering'), LynStr('9 Ortigas Ave, San Juan'), LynStr('active'), LynInt(0), LynStr('none'), LynFloat(0), LynInt(1), LynStr('director'), LynFloat(60000), LynFloat(31000), LynFloat(25000), LynInt(260), LynFloat(0), LynStr('2025-02-20T09:00:00.000Z'), LynStr('Elena Santos'), LynStr('2025-02-20T10:00:00.000Z')]
    );
    DbExec(
      'INSERT INTO members (id, member_code, name, email, password_hash, phone, department, address, status, is_employee, staff_role, monthly_salary, is_director, board_role, share_capital, regular_savings, time_deposit, reward_points, pledged_share_capital, created_at, approved_by, approved_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(7), LynStr('COOP-2026-007'), LynStr('Lia Navarro'), LynStr('lia@coop.local'), LynStr(DemoHash), LynStr('0917-555-0107'), LynStr('Customer Care'), LynStr('77 Taft Ave, Manila'), LynStr('pending'), LynInt(0), LynStr('none'), LynFloat(0), LynInt(0), LynStr('none'), LynFloat(0), LynFloat(0), LynFloat(0), LynInt(0), LynFloat(5000), LynStr('2026-11-29T14:20:00.000Z'), LynNull, LynNull]
    );

    // 4 Loan Configs
    DbExec(
      'INSERT INTO loan_configs (id, code, name, description, interest_rate_annual, interest_method, min_amount, max_amount, min_term_months, max_term_months, processing_fee_pct, required_co_makers, min_share_capital_ratio, board_approval_above, is_appliance, active) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(1), LynStr('REG'), LynStr('Regular Multi-Purpose Loan'), LynStr('Flexible member loan for education, home repair, or personal needs.'), LynFloat(12), LynStr('diminishing'), LynFloat(5000), LynFloat(150000), LynInt(3), LynInt(24), LynFloat(2), LynInt(2), LynFloat(0.25), LynFloat(50000), LynInt(0), LynInt(1)]
    );
    DbExec(
      'INSERT INTO loan_configs (id, code, name, description, interest_rate_annual, interest_method, min_amount, max_amount, min_term_months, max_term_months, processing_fee_pct, required_co_makers, min_share_capital_ratio, board_approval_above, is_appliance, active) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(2), LynStr('EMG'), LynStr('Emergency Assistance Loan'), LynStr('Fast-track assistance for medical or urgent family needs.'), LynFloat(6), LynStr('flat'), LynFloat(2000), LynFloat(30000), LynInt(3), LynInt(12), LynFloat(1), LynInt(1), LynFloat(0.1), LynFloat(25000), LynInt(0), LynInt(1)]
    );
    DbExec(
      'INSERT INTO loan_configs (id, code, name, description, interest_rate_annual, interest_method, min_amount, max_amount, min_term_months, max_term_months, processing_fee_pct, required_co_makers, min_share_capital_ratio, board_approval_above, is_appliance, active) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(3), LynStr('APP'), LynStr('Appliance & Gadget Loan'), LynStr('Zero-hassle financing for Coop Mart appliances and laptops.'), LynFloat(10), LynStr('flat'), LynFloat(5000), LynFloat(100000), LynInt(6), LynInt(24), LynFloat(1.5), LynInt(1), LynFloat(0.15), LynFloat(40000), LynInt(1), LynInt(1)]
    );
    DbExec(
      'INSERT INTO loan_configs (id, code, name, description, interest_rate_annual, interest_method, min_amount, max_amount, min_term_months, max_term_months, processing_fee_pct, required_co_makers, min_share_capital_ratio, board_approval_above, is_appliance, active) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(4), LynStr('CAL'), LynStr('Calamity & Livelihood Loan'), LynStr('Low-rate recovery and small-enterprise support for active members.'), LynFloat(4), LynStr('diminishing'), LynFloat(5000), LynFloat(80000), LynInt(6), LynInt(36), LynFloat(0.5), LynInt(1), LynFloat(0.1), LynFloat(50000), LynInt(0), LynInt(1)]
    );

    // 8 Store Products (5 appliance-eligible + 3 grocery/home)
    DbExec('INSERT INTO store_products (id, sku, name, category, retail_price, member_price, stock, appliance_eligible, warranty_months, description) VALUES (?,?,?,?,?,?,?,?,?,?)',
      [LynInt(1), LynStr('APP-REF-230'), LynStr('FrostFree Inverter Refrigerator 8.2 cu.ft'), LynStr('Appliances'), LynFloat(24990), LynFloat(22490), LynInt(8), LynInt(1), LynInt(24), LynStr('Energy-saving dual-cooling inverter refrigerator with tempered glass shelves.')]);
    DbExec('INSERT INTO store_products (id, sku, name, category, retail_price, member_price, stock, appliance_eligible, warranty_months, description) VALUES (?,?,?,?,?,?,?,?,?,?)',
      [LynInt(2), LynStr('APP-AC-150'), LynStr('EcoCool Split-Type Inverter Aircon 1.5HP'), LynStr('Appliances'), LynFloat(32500), LynFloat(29500), LynInt(6), LynInt(1), LynInt(36), LynStr('Whisper-quiet 1.5HP inverter air conditioner with fast cool mode.')]);
    DbExec('INSERT INTO store_products (id, sku, name, category, retail_price, member_price, stock, appliance_eligible, warranty_months, description) VALUES (?,?,?,?,?,?,?,?,?,?)',
      [LynInt(3), LynStr('APP-WM-080'), LynStr('TurboWash Automatic Washing Machine 8.5kg'), LynStr('Appliances'), LynFloat(18500), LynFloat(16800), LynInt(10), LynInt(1), LynInt(24), LynStr('Top-load fully automatic washer with tub clean and air-dry spin.')]);
    DbExec('INSERT INTO store_products (id, sku, name, category, retail_price, member_price, stock, appliance_eligible, warranty_months, description) VALUES (?,?,?,?,?,?,?,?,?,?)',
      [LynInt(4), LynStr('APP-TV-055'), LynStr('VisionPlus 55" 4K UHD Google Smart TV'), LynStr('Appliances'), LynFloat(27900), LynFloat(24900), LynInt(5), LynInt(1), LynInt(24), LynStr('4K HDR display with Dolby Audio and built-in streaming apps.')]);
    DbExec('INSERT INTO store_products (id, sku, name, category, retail_price, member_price, stock, appliance_eligible, warranty_months, description) VALUES (?,?,?,?,?,?,?,?,?,?)',
      [LynInt(5), LynStr('TECH-LT-014'), LynStr('WorkPro 14" Ryzen 5 Laptop (16GB / 512GB)'), LynStr('Tech & Work'), LynFloat(36900), LynFloat(33500), LynInt(7), LynInt(1), LynInt(12), LynStr('Lightweight productivity laptop suitable for work-from-home & students.')]);
    DbExec('INSERT INTO store_products (id, sku, name, category, retail_price, member_price, stock, appliance_eligible, warranty_months, description) VALUES (?,?,?,?,?,?,?,?,?,?)',
      [LynInt(6), LynStr('GRO-RICE-25'), LynStr('Dinorado Premium Rice (25kg Sack)'), LynStr('Groceries'), LynFloat(1650), LynFloat(1480), LynInt(65), LynInt(0), LynInt(0), LynStr('Fresh harvest aromatic white rice sourced directly from partner farmers.')]);
    DbExec('INSERT INTO store_products (id, sku, name, category, retail_price, member_price, stock, appliance_eligible, warranty_months, description) VALUES (?,?,?,?,?,?,?,?,?,?)',
      [LynInt(7), LynStr('GRO-OIL-05'), LynStr('Coop Harvest Cooking Oil (5L)'), LynStr('Groceries'), LynFloat(540), LynFloat(485), LynInt(42), LynInt(0), LynInt(0), LynStr('Pure fortified vegetable cooking oil for household kitchens.')]);
    DbExec('INSERT INTO store_products (id, sku, name, category, retail_price, member_price, stock, appliance_eligible, warranty_months, description) VALUES (?,?,?,?,?,?,?,?,?,?)',
      [LynInt(8), LynStr('HOM-FAN-016'), LynStr('BreezeMax DC Inverter Stand Fan 16"'), LynStr('Home & Living'), LynFloat(2890), LynFloat(2490), LynInt(18), LynInt(0), LynInt(12), LynStr('12-speed brushless DC stand fan with remote control and timer.')]);

    // 3 Loans
    Sched1Json := BuildInitialLoan1ScheduleJson(TotalPay1, RemBal1, Monthly1, TotalInt1, Fee1, Net1);
    Votes3Json := LynArr([
      LynObj([
        LynStr('memberId'), LynInt(1),
        LynStr('memberName'), LynStr('Elena Santos'),
        LynStr('vote'), LynStr('approve'),
        LynStr('note'), LynStr('Good standing & ample CBU.'),
        LynStr('votedAt'), LynStr('2026-11-30T10:00:00.000Z')
      ])
    ]).ToJson;

    DbExec(
      'INSERT INTO loans (id, loan_number, member_id, member_name, config_id, config_code, config_name, is_appliance, appliance_product_id, appliance_name, order_id, cash_price, down_payment, principal, term_months, interest_rate_annual, interest_method, processing_fee, net_proceeds, monthly_payment, total_interest, total_payable, remaining_balance, purpose, status, delivery_status, staff_reviewed_by, board_votes_json, rejection_reason, schedule_json, created_at, disbursed_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(1), LynStr('LN-2026-0001'), LynInt(3), LynStr('Carla Mendoza'), LynInt(1), LynStr('REG'), LynStr('Regular Multi-Purpose Loan'), LynInt(0), LynNull, LynNull, LynNull, LynFloat(0), LynFloat(0), LynFloat(30000), LynInt(6), LynFloat(12), LynStr('diminishing'), LynFloat(Fee1), LynFloat(Net1), LynFloat(Monthly1), LynFloat(TotalInt1), LynFloat(TotalPay1), LynFloat(RemBal1), LynStr('Tuition & semester books'), LynStr('active'), LynNull, LynStr('Marco Reyes'), LynStr('[]'), LynNull, LynStr(Sched1Json), LynStr('2026-08-25T09:30:00.000Z'), LynStr('2026-09-01T09:00:00.000Z')]
    );
    DbExec(
      'INSERT INTO loans (id, loan_number, member_id, member_name, config_id, config_code, config_name, is_appliance, appliance_product_id, appliance_name, order_id, cash_price, down_payment, principal, term_months, interest_rate_annual, interest_method, processing_fee, net_proceeds, monthly_payment, total_interest, total_payable, remaining_balance, purpose, status, delivery_status, staff_reviewed_by, board_votes_json, rejection_reason, schedule_json, created_at, disbursed_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(2), LynStr('LN-2026-0002'), LynInt(5), LynStr('Sofia Cruz'), LynInt(3), LynStr('APP'), LynStr('Appliance & Gadget Loan'), LynInt(1), LynInt(1), LynStr('FrostFree Inverter Refrigerator 8.2 cu.ft'), LynInt(2), LynFloat(22490), LynFloat(2490), LynFloat(20000), LynInt(12), LynFloat(10), LynStr('flat'), LynFloat(300), LynFloat(19700), LynFloat(1833.33), LynFloat(2000), LynFloat(22000), LynFloat(22000), LynStr('Appliance Loan: FrostFree Inverter Refrigerator 8.2 cu.ft'), LynStr('awaiting_comakers'), LynStr('pending_approval'), LynNull, LynStr('[]'), LynNull, LynStr('[]'), LynStr('2026-11-28T11:00:00.000Z'), LynNull]
    );
    DbExec(
      'INSERT INTO loans (id, loan_number, member_id, member_name, config_id, config_code, config_name, is_appliance, appliance_product_id, appliance_name, order_id, cash_price, down_payment, principal, term_months, interest_rate_annual, interest_method, processing_fee, net_proceeds, monthly_payment, total_interest, total_payable, remaining_balance, purpose, status, delivery_status, staff_reviewed_by, board_votes_json, rejection_reason, schedule_json, created_at, disbursed_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(3), LynStr('LN-2026-0003'), LynInt(3), LynStr('Carla Mendoza'), LynInt(1), LynStr('REG'), LynStr('Regular Multi-Purpose Loan'), LynInt(0), LynNull, LynNull, LynNull, LynFloat(0), LynFloat(0), LynFloat(65000), LynInt(12), LynFloat(12), LynStr('diminishing'), LynFloat(1300), LynFloat(63700), LynFloat(5775.17), LynFloat(4302.04), LynFloat(69302.04), LynFloat(69302.04), LynStr('Home solar backup installation'), LynStr('pending_board'), LynNull, LynStr('Marco Reyes'), LynStr(Votes3Json), LynNull, LynStr('[]'), LynStr('2026-11-27T15:00:00.000Z'), LynNull]
    );

    // 5 Co-Maker Requests
    DbExec('INSERT INTO co_maker_requests (id, loan_id, loan_number, borrower_id, borrower_name, co_maker_id, co_maker_name, guaranteed_amount, status, note, responded_at) VALUES (?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(1), LynInt(1), LynStr('LN-2026-0001'), LynInt(3), LynStr('Carla Mendoza'), LynInt(2), LynStr('Marco Reyes'), LynFloat(15000), LynStr('accepted'), LynStr('Approved co-maker commitment.'), LynStr('2026-08-26T08:00:00.000Z')]);
    DbExec('INSERT INTO co_maker_requests (id, loan_id, loan_number, borrower_id, borrower_name, co_maker_id, co_maker_name, guaranteed_amount, status, note, responded_at) VALUES (?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(2), LynInt(1), LynStr('LN-2026-0001'), LynInt(3), LynStr('Carla Mendoza'), LynInt(6), LynStr('Ramon Torres'), LynFloat(15000), LynStr('accepted'), LynStr('Happy to co-make.'), LynStr('2026-08-26T09:15:00.000Z')]);
    DbExec('INSERT INTO co_maker_requests (id, loan_id, loan_number, borrower_id, borrower_name, co_maker_id, co_maker_name, guaranteed_amount, status, note, responded_at) VALUES (?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(3), LynInt(2), LynStr('LN-2026-0002'), LynInt(5), LynStr('Sofia Cruz'), LynInt(3), LynStr('Carla Mendoza'), LynFloat(20000), LynStr('pending'), LynNull, LynNull]);
    DbExec('INSERT INTO co_maker_requests (id, loan_id, loan_number, borrower_id, borrower_name, co_maker_id, co_maker_name, guaranteed_amount, status, note, responded_at) VALUES (?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(4), LynInt(3), LynStr('LN-2026-0003'), LynInt(3), LynStr('Carla Mendoza'), LynInt(2), LynStr('Marco Reyes'), LynFloat(32500), LynStr('accepted'), LynStr('Verified repayment capacity.'), LynStr('2026-11-28T09:00:00.000Z')]);
    DbExec('INSERT INTO co_maker_requests (id, loan_id, loan_number, borrower_id, borrower_name, co_maker_id, co_maker_name, guaranteed_amount, status, note, responded_at) VALUES (?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(5), LynInt(3), LynStr('LN-2026-0003'), LynInt(3), LynStr('Carla Mendoza'), LynInt(4), LynStr('David Lim'), LynFloat(32500), LynStr('accepted'), LynStr('CBU ratio verified.'), LynStr('2026-11-28T11:30:00.000Z')]);

    // 2 Store Orders
    Ord1Items := LynArr([
      LynObj([LynStr('productId'), LynInt(6), LynStr('name'), LynStr('Dinorado Premium Rice (25kg Sack)'), LynStr('qty'), LynInt(2), LynStr('unitPrice'), LynFloat(1480), LynStr('subtotal'), LynFloat(2960), LynStr('applianceEligible'), LynBool(False)]),
      LynObj([LynStr('productId'), LynInt(7), LynStr('name'), LynStr('Coop Harvest Cooking Oil (5L)'), LynStr('qty'), LynInt(1), LynStr('unitPrice'), LynFloat(485), LynStr('subtotal'), LynFloat(485), LynStr('applianceEligible'), LynBool(False)])
    ]).ToJson;
    Ord2Items := LynArr([
      LynObj([LynStr('productId'), LynInt(1), LynStr('name'), LynStr('FrostFree Inverter Refrigerator 8.2 cu.ft'), LynStr('qty'), LynInt(1), LynStr('unitPrice'), LynFloat(22490), LynStr('subtotal'), LynFloat(22490), LynStr('applianceEligible'), LynBool(True)])
    ]).ToJson;

    DbExec('INSERT INTO store_orders (id, order_number, member_id, member_name, items_json, total_amount, payment_method, fulfillment_type, delivery_address, status, loan_id, created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(1), LynStr('ORD-2026-001'), LynInt(3), LynStr('Carla Mendoza'), LynStr(Ord1Items), LynFloat(3445), LynStr('savings_deduct'), LynStr('pickup'), LynStr('Coop Mart Counter'), LynStr('completed'), LynNull, LynStr('2026-11-15T10:30:00.000Z')]);
    DbExec('INSERT INTO store_orders (id, order_number, member_id, member_name, items_json, total_amount, payment_method, fulfillment_type, delivery_address, status, loan_id, created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(2), LynStr('ORD-2026-002'), LynInt(5), LynStr('Sofia Cruz'), LynStr(Ord2Items), LynFloat(22490), LynStr('appliance_loan'), LynStr('delivery'), LynStr('41 Shaw Blvd, Mandaluyong'), LynStr('awaiting_loan_approval'), LynInt(2), LynStr('2026-11-28T11:00:00.000Z')]);

    // 3 Petty Cash Vouchers + 1 Replenishment
    DbExec('INSERT INTO petty_cash_vouchers (id, voucher_no, requested_by_id, requested_by_name, payee, category, purpose, amount, actual_spent, receipt_ref, status, approved_by, created_at, updated_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(1), LynStr('PCV-2026-011'), LynInt(2), LynStr('Marco Reyes'), LynStr('Metro Office Depot'), LynStr('Office Supplies'), LynStr('Loan voucher forms, thermal paper rolls, and toner'), LynFloat(3200), LynFloat(3150), LynStr('OR-88412'), LynStr('liquidated'), LynStr('David Lim'), LynStr('2026-11-10T09:00:00.000Z'), LynStr('2026-11-11T15:00:00.000Z')]);
    DbExec('INSERT INTO petty_cash_vouchers (id, voucher_no, requested_by_id, requested_by_name, payee, category, purpose, amount, actual_spent, receipt_ref, status, approved_by, created_at, updated_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(2), LynStr('PCV-2026-012'), LynInt(5), LynStr('Sofia Cruz'), LynStr('QuickFix Logistics'), LynStr('Delivery Fuel'), LynStr('Appliance van fuel & toll for member deliveries'), LynFloat(3400), LynNull, LynStr('TMP-9920'), LynStr('disbursed'), LynStr('David Lim'), LynStr('2026-11-24T13:20:00.000Z'), LynStr('2026-11-24T14:00:00.000Z')]);
    DbExec('INSERT INTO petty_cash_vouchers (id, voucher_no, requested_by_id, requested_by_name, payee, category, purpose, amount, actual_spent, receipt_ref, status, approved_by, created_at, updated_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)',
      [LynInt(3), LynStr('PCV-2026-013'), LynInt(5), LynStr('Sofia Cruz'), LynStr('Bayanihan Catering'), LynStr('Board Meeting'), LynStr('Refreshments for December Board & Credit Committee review'), LynFloat(2400), LynNull, LynStr('EST-104'), LynStr('requested'), LynNull, LynStr('2026-12-01T09:10:00.000Z'), LynStr('2026-12-01T09:10:00.000Z')]);

    DbExec('INSERT INTO petty_cash_replenishments (id, amount, by_name, note, created_at) VALUES (?,?,?,?,?)',
      [LynInt(1), LynFloat(12000), LynStr('David Lim'), LynStr('November mid-month replenishment'), LynStr('2026-11-05T16:00:00.000Z')]);

    // 3 Board Resolutions
    Res1Votes := LynArr([
      LynObj([LynStr('memberId'), LynInt(1), LynStr('memberName'), LynStr('Elena Santos'), LynStr('vote'), LynStr('approve'), LynStr('remark'), LynStr('Supports member retention.'), LynStr('votedAt'), LynStr('2026-11-12T10:00:00.000Z')]),
      LynObj([LynStr('memberId'), LynInt(4), LynStr('memberName'), LynStr('David Lim'), LynStr('vote'), LynStr('approve'), LynStr('remark'), LynStr('Covered by net surplus.'), LynStr('votedAt'), LynStr('2026-11-12T10:05:00.000Z')]),
      LynObj([LynStr('memberId'), LynInt(6), LynStr('memberName'), LynStr('Ramon Torres'), LynStr('vote'), LynStr('approve'), LynStr('remark'), LynStr('Concur.'), LynStr('votedAt'), LynStr('2026-11-12T10:20:00.000Z')])
    ]).ToJson;
    Res2Votes := LynArr([
      LynObj([LynStr('memberId'), LynInt(1), LynStr('memberName'), LynStr('Elena Santos'), LynStr('vote'), LynStr('approve'), LynStr('remark'), LynStr('Necessary for Q4 delivery volume.'), LynStr('votedAt'), LynStr('2026-11-29T09:30:00.000Z')])
    ]).ToJson;
    Res3Votes := LynArr([
      LynObj([LynStr('memberId'), LynInt(6), LynStr('memberName'), LynStr('Ramon Torres'), LynStr('vote'), LynStr('approve'), LynStr('remark'), LynStr('Boosts savings & store patronage.'), LynStr('votedAt'), LynStr('2026-11-30T11:00:00.000Z')])
    ]).ToJson;

    DbExec('INSERT INTO board_resolutions (id, code, title, category, summary, proposed_by, status, votes_json, created_at) VALUES (?,?,?,?,?,?,?,?,?)',
      [LynInt(1), LynStr('RES-2026-01'), LynStr('Adopt 4.5% Annual Share Capital Dividend Target'), LynStr('Dividends & Savings'), LynStr('Authorize Treasurer to target a 4.5% annual share capital dividend and 2.5% regular savings interest rate for year-end distribution.'), LynStr('David Lim'), LynStr('passed'), LynStr(Res1Votes), LynStr('2026-11-11T09:00:00.000Z')]);
    DbExec('INSERT INTO board_resolutions (id, code, title, category, summary, proposed_by, status, votes_json, created_at) VALUES (?,?,?,?,?,?,?,?,?)',
      [LynInt(2), LynStr('RES-2026-02'), LynStr('Increase Petty Cash Fund Ceiling from ₱25,000 to ₱35,000'), LynStr('Treasury & Petty Cash'), LynStr('Expand revolving petty cash fund ceiling to accommodate higher Coop Mart delivery volume.'), LynStr('Elena Santos'), LynStr('open'), LynStr(Res2Votes), LynStr('2026-11-29T09:00:00.000Z')]);
    DbExec('INSERT INTO board_resolutions (id, code, title, category, summary, proposed_by, status, votes_json, created_at) VALUES (?,?,?,?,?,?,?,?,?)',
      [LynInt(3), LynStr('RES-2026-03'), LynStr('Approve 2026 General Assembly Raffle Budget (₱60,000)'), LynStr('Member Engagement'), LynStr('Allocate ₱60,000 from Member Welfare Reserve for prizes in the Annual General Assembly Grand Raffle.'), LynStr('Ramon Torres'), LynStr('open'), LynStr(Res3Votes), LynStr('2026-11-30T10:45:00.000Z')]);

    // 2 Raffles + 12 Raffle Tickets
    Raf1Prizes := LynArr([
      LynObj([LynStr('tier'), LynStr('Grand Prize'), LynStr('prizeName'), LynStr('55" 4K UHD Google Smart TV'), LynStr('winnerTicketNo'), LynNull, LynStr('winnerMemberId'), LynNull, LynStr('winnerName'), LynNull, LynStr('drawnAt'), LynNull]),
      LynObj([LynStr('tier'), LynStr('2nd Prize'), LynStr('prizeName'), LynStr('₱15,000 Savings Credit'), LynStr('winnerTicketNo'), LynNull, LynStr('winnerMemberId'), LynNull, LynStr('winnerName'), LynNull, LynStr('drawnAt'), LynNull]),
      LynObj([LynStr('tier'), LynStr('3rd Prize'), LynStr('prizeName'), LynStr('Coop Mart ₱5,000 Grocery Basket'), LynStr('winnerTicketNo'), LynNull, LynStr('winnerMemberId'), LynNull, LynStr('winnerName'), LynNull, LynStr('drawnAt'), LynNull])
    ]).ToJson;
    Raf2Prizes := LynArr([
      LynObj([LynStr('tier'), LynStr('1st Prize'), LynStr('prizeName'), LynStr('₱10,000 Time Deposit Boost'), LynStr('winnerTicketNo'), LynStr('MY26-0004'), LynStr('winnerMemberId'), LynInt(3), LynStr('winnerName'), LynStr('Carla Mendoza'), LynStr('drawnAt'), LynStr('2026-07-15T16:00:00.000Z')]),
      LynObj([LynStr('tier'), LynStr('2nd Prize'), LynStr('prizeName'), LynStr('BreezeMax DC Inverter Stand Fan'), LynStr('winnerTicketNo'), LynStr('MY26-0002'), LynStr('winnerMemberId'), LynInt(2), LynStr('winnerName'), LynStr('Marco Reyes'), LynStr('drawnAt'), LynStr('2026-07-15T16:05:00.000Z')])
    ]).ToJson;

    DbExec('INSERT INTO raffles (id, title, description, draw_date, status, prizes_json) VALUES (?,?,?,?,?,?)',
      [LynInt(1), LynStr('Annual General Assembly Grand Raffle 2026'), LynStr('Every ₱5,000 in Share Capital or Savings earns 1 official raffle stub!'), LynStr('2026-12-20'), LynStr('open'), LynStr(Raf1Prizes)]);
    DbExec('INSERT INTO raffles (id, title, description, draw_date, status, prizes_json) VALUES (?,?,?,?,?,?)',
      [LynInt(2), LynStr('Mid-Year Savers Loyalty Draw'), LynStr('Mid-year appreciation draw for active savers with zero late loan payments.'), LynStr('2026-07-15'), LynStr('completed'), LynStr(Raf2Prizes)]);

    DbExec('INSERT INTO raffle_tickets (raffle_id, ticket_no, member_id, member_name, reason, issued_at) VALUES (?,?,?,?,?,?)', [LynInt(1), LynStr('GA26-0001'), LynInt(1), LynStr('Elena Santos'), LynStr('Share Capital Loyalty'), LynStr('2026-11-20T09:00:00.000Z')]);
    DbExec('INSERT INTO raffle_tickets (raffle_id, ticket_no, member_id, member_name, reason, issued_at) VALUES (?,?,?,?,?,?)', [LynInt(1), LynStr('GA26-0002'), LynInt(1), LynStr('Elena Santos'), LynStr('Share Capital Loyalty'), LynStr('2026-11-20T09:00:00.000Z')]);
    DbExec('INSERT INTO raffle_tickets (raffle_id, ticket_no, member_id, member_name, reason, issued_at) VALUES (?,?,?,?,?,?)', [LynInt(1), LynStr('GA26-0003'), LynInt(2), LynStr('Marco Reyes'), LynStr('Early Bird Member'), LynStr('2026-11-20T09:05:00.000Z')]);
    DbExec('INSERT INTO raffle_tickets (raffle_id, ticket_no, member_id, member_name, reason, issued_at) VALUES (?,?,?,?,?,?)', [LynInt(1), LynStr('GA26-0004'), LynInt(3), LynStr('Carla Mendoza'), LynStr('Store Patronage'), LynStr('2026-11-20T09:10:00.000Z')]);
    DbExec('INSERT INTO raffle_tickets (raffle_id, ticket_no, member_id, member_name, reason, issued_at) VALUES (?,?,?,?,?,?)', [LynInt(1), LynStr('GA26-0005'), LynInt(3), LynStr('Carla Mendoza'), LynStr('On-Time Loan Payor'), LynStr('2026-11-20T09:12:00.000Z')]);
    DbExec('INSERT INTO raffle_tickets (raffle_id, ticket_no, member_id, member_name, reason, issued_at) VALUES (?,?,?,?,?,?)', [LynInt(1), LynStr('GA26-0006'), LynInt(4), LynStr('David Lim'), LynStr('Share Capital Loyalty'), LynStr('2026-11-20T09:15:00.000Z')]);
    DbExec('INSERT INTO raffle_tickets (raffle_id, ticket_no, member_id, member_name, reason, issued_at) VALUES (?,?,?,?,?,?)', [LynInt(1), LynStr('GA26-0007'), LynInt(5), LynStr('Sofia Cruz'), LynStr('Staff Welfare Bonus'), LynStr('2026-11-20T09:20:00.000Z')]);
    DbExec('INSERT INTO raffle_tickets (raffle_id, ticket_no, member_id, member_name, reason, issued_at) VALUES (?,?,?,?,?,?)', [LynInt(1), LynStr('GA26-0008'), LynInt(6), LynStr('Ramon Torres'), LynStr('Share Capital Loyalty'), LynStr('2026-11-20T09:25:00.000Z')]);
    DbExec('INSERT INTO raffle_tickets (raffle_id, ticket_no, member_id, member_name, reason, issued_at) VALUES (?,?,?,?,?,?)', [LynInt(2), LynStr('MY26-0001'), LynInt(1), LynStr('Elena Santos'), LynStr('Mid-Year Saver'), LynStr('2026-07-01T09:00:00.000Z')]);
    DbExec('INSERT INTO raffle_tickets (raffle_id, ticket_no, member_id, member_name, reason, issued_at) VALUES (?,?,?,?,?,?)', [LynInt(2), LynStr('MY26-0002'), LynInt(2), LynStr('Marco Reyes'), LynStr('Mid-Year Saver'), LynStr('2026-07-01T09:00:00.000Z')]);
    DbExec('INSERT INTO raffle_tickets (raffle_id, ticket_no, member_id, member_name, reason, issued_at) VALUES (?,?,?,?,?,?)', [LynInt(2), LynStr('MY26-0003'), LynInt(6), LynStr('Ramon Torres'), LynStr('Mid-Year Saver'), LynStr('2026-07-01T09:00:00.000Z')]);
    DbExec('INSERT INTO raffle_tickets (raffle_id, ticket_no, member_id, member_name, reason, issued_at) VALUES (?,?,?,?,?,?)', [LynInt(2), LynStr('MY26-0004'), LynInt(3), LynStr('Carla Mendoza'), LynStr('Mid-Year Saver'), LynStr('2026-07-01T09:00:00.000Z')]);

    // 7 Savings Transactions
    DbExec('INSERT INTO savings_txns (member_id, member_name, account_type, txn_type, amount, balance_after, reference, note, created_at) VALUES (?,?,?,?,?,?,?,?,?)',
      [LynInt(3), LynStr('Carla Mendoza'), LynStr('share_capital'), LynStr('deposit'), LynFloat(32000), LynFloat(32000), LynStr('CBU-INIT'), LynStr('Initial & monthly CBU buildup'), LynStr('2026-08-01T09:00:00.000Z')]);
    DbExec('INSERT INTO savings_txns (member_id, member_name, account_type, txn_type, amount, balance_after, reference, note, created_at) VALUES (?,?,?,?,?,?,?,?,?)',
      [LynInt(3), LynStr('Carla Mendoza'), LynStr('regular_savings'), LynStr('loan_disbursement'), LynFloat(29400), LynFloat(29400), LynStr('LN-2026-0001'), LynStr('Net proceeds credited (fee ₱600)'), LynStr('2026-09-01T09:00:00.000Z')]);
    DbExec('INSERT INTO savings_txns (member_id, member_name, account_type, txn_type, amount, balance_after, reference, note, created_at) VALUES (?,?,?,?,?,?,?,?,?)',
      [LynInt(3), LynStr('Carla Mendoza'), LynStr('regular_savings'), LynStr('loan_repayment'), LynFloat(-5176.45), LynFloat(24223.55), LynStr('LN-2026-0001'), LynStr('Installment #1 payment from savings'), LynStr('2026-10-01T10:15:00.000Z')]);
    DbExec('INSERT INTO savings_txns (member_id, member_name, account_type, txn_type, amount, balance_after, reference, note, created_at) VALUES (?,?,?,?,?,?,?,?,?)',
      [LynInt(3), LynStr('Carla Mendoza'), LynStr('regular_savings'), LynStr('loan_repayment'), LynFloat(-5176.45), LynFloat(19047.10), LynStr('LN-2026-0001'), LynStr('Installment #2 payment from savings'), LynStr('2026-11-01T10:15:00.000Z')]);
    DbExec('INSERT INTO savings_txns (member_id, member_name, account_type, txn_type, amount, balance_after, reference, note, created_at) VALUES (?,?,?,?,?,?,?,?,?)',
      [LynInt(3), LynStr('Carla Mendoza'), LynStr('regular_savings'), LynStr('store_purchase'), LynFloat(-3445), LynFloat(19800), LynStr('ORD-2026-001'), LynStr('Coop Mart rice & cooking oil'), LynStr('2026-11-15T10:30:00.000Z')]);
    DbExec('INSERT INTO savings_txns (member_id, member_name, account_type, txn_type, amount, balance_after, reference, note, created_at) VALUES (?,?,?,?,?,?,?,?,?)',
      [LynInt(1), LynStr('Elena Santos'), LynStr('share_capital'), LynStr('deposit'), LynFloat(85000), LynFloat(85000), LynStr('CBU-2026'), LynStr('Share capital contributions'), LynStr('2026-10-10T09:00:00.000Z')]);
    DbExec('INSERT INTO savings_txns (member_id, member_name, account_type, txn_type, amount, balance_after, reference, note, created_at) VALUES (?,?,?,?,?,?,?,?,?)',
      [LynInt(2), LynStr('Marco Reyes'), LynStr('regular_savings'), LynStr('deposit'), LynFloat(26500), LynFloat(26500), LynStr('SAV-2026'), LynStr('Payroll savings allocation'), LynStr('2026-11-05T09:00:00.000Z')]);

    // 3 Audit Logs
    DbExec('INSERT INTO audit_logs (actor_name, action, target, detail, created_at) VALUES (?,?,?,?,?)',
      [LynStr('Elena Santos'), LynStr('BOARD_RESOLUTION'), LynStr('RES-2026-01'), LynStr('Passed 4.5% dividend target resolution'), LynStr('2026-11-12T10:20:00.000Z')]);
    DbExec('INSERT INTO audit_logs (actor_name, action, target, detail, created_at) VALUES (?,?,?,?,?)',
      [LynStr('Marco Reyes'), LynStr('LOAN_REVIEW'), LynStr('LN-2026-0003'), LynStr('Endorsed ₱65,000 loan to Board for approval'), LynStr('2026-11-29T16:10:00.000Z')]);
    DbExec('INSERT INTO audit_logs (actor_name, action, target, detail, created_at) VALUES (?,?,?,?,?)',
      [LynStr('Lia Navarro'), LynStr('MEMBER_SIGNUP'), LynStr('COOP-2026-007'), LynStr('New membership application submitted'), LynStr('2026-11-29T14:20:00.000Z')]);

    LynDbInstance.CommitTx;
  except
    LynDbInstance.RollbackTx;
    raise;
  end;
end;

procedure BootstrapInit;
begin
  RegisterCoopPermissions;
  CreateSchema;
  SeedDemoData;
end;

end.
