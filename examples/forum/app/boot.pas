unit boot;

{$mode objfpc}{$H+}

interface

procedure BootstrapInit;

implementation

uses
  SysUtils, Classes, DateUtils,
  lyn_types, lyn_db, lyn_auth, lyn_crypto,
  forum_format, forum_markdown, forum_users_notify, forum_search, forum_data, forum_messages;

const
  DEMO_PASSWORD = 'agora-demo';

procedure RegisterPermissions;
begin
  LynPermRegister('forum.post', 'Create threads and replies', 'Forum');
  LynPermRegister('forum.vote', 'Vote and react on posts', 'Forum');
  LynPermRegister('forum.flag', 'Flag posts for moderation', 'Forum');
  LynPermRegister('forum.moderate', 'Moderate threads, posts, and reports', 'Moderation');
  LynPermRegister('forum.admin', 'Manage member roles and settings', 'Administration');
  LynPermRegister('admin.access', 'Access Lyn Admin Console', 'Administration');

  LynPermGrantRole('member', 'forum.post');
  LynPermGrantRole('member', 'forum.vote');
  LynPermGrantRole('member', 'forum.flag');

  LynPermGrantRole('moderator', 'forum.post');
  LynPermGrantRole('moderator', 'forum.vote');
  LynPermGrantRole('moderator', 'forum.flag');
  LynPermGrantRole('moderator', 'forum.moderate');

  LynPermGrantRole('admin', 'forum.post');
  LynPermGrantRole('admin', 'forum.vote');
  LynPermGrantRole('admin', 'forum.flag');
  LynPermGrantRole('admin', 'forum.moderate');
  LynPermGrantRole('admin', 'forum.admin');
  LynPermGrantRole('admin', 'admin.access');
end;

procedure EnsureSchema;
begin
  DbExec(
    'CREATE TABLE IF NOT EXISTS users (' +
    '  id INTEGER PRIMARY KEY,' +
    '  username TEXT NOT NULL UNIQUE COLLATE NOCASE,' +
    '  display_name TEXT NOT NULL,' +
    '  email TEXT NOT NULL UNIQUE COLLATE NOCASE,' +
    '  password_hash TEXT NOT NULL,' +
    '  role TEXT NOT NULL DEFAULT ''member'' CHECK (role IN (''admin'', ''moderator'', ''member'')),' +
    '  reputation INTEGER NOT NULL DEFAULT 1,' +
    '  trust_level INTEGER NOT NULL DEFAULT 0,' +
    '  bio TEXT NOT NULL DEFAULT '''',' +
    '  location TEXT NOT NULL DEFAULT '''',' +
    '  hue INTEGER NOT NULL DEFAULT 200,' +
    '  post_count INTEGER NOT NULL DEFAULT 0,' +
    '  thread_count INTEGER NOT NULL DEFAULT 0,' +
    '  solution_count INTEGER NOT NULL DEFAULT 0,' +
    '  created_at INTEGER NOT NULL,' +
    '  last_seen_at INTEGER NOT NULL,' +
    '  suspended_until INTEGER NOT NULL DEFAULT 0,' +
    '  suspend_reason TEXT NOT NULL DEFAULT '''',' +
    '  email_digest INTEGER NOT NULL DEFAULT 1,' +
    '  notify_mentions INTEGER NOT NULL DEFAULT 1,' +
    '  notify_reactions INTEGER NOT NULL DEFAULT 1' +
    ');' +

    'CREATE TABLE IF NOT EXISTS categories (' +
    '  id INTEGER PRIMARY KEY,' +
    '  parent_id INTEGER REFERENCES categories(id),' +
    '  slug TEXT NOT NULL UNIQUE,' +
    '  name TEXT NOT NULL,' +
    '  description TEXT NOT NULL DEFAULT '''',' +
    '  color TEXT NOT NULL DEFAULT ''#4f46e5'',' +
    '  position INTEGER NOT NULL DEFAULT 0,' +
    '  min_trust_to_post INTEGER NOT NULL DEFAULT 0,' +
    '  staff_only INTEGER NOT NULL DEFAULT 0,' +
    '  qa INTEGER NOT NULL DEFAULT 0,' +
    '  thread_count INTEGER NOT NULL DEFAULT 0,' +
    '  post_count INTEGER NOT NULL DEFAULT 0' +
    ');' +

    'CREATE TABLE IF NOT EXISTS threads (' +
    '  id INTEGER PRIMARY KEY,' +
    '  category_id INTEGER NOT NULL REFERENCES categories(id),' +
    '  user_id INTEGER NOT NULL REFERENCES users(id),' +
    '  title TEXT NOT NULL,' +
    '  created_at INTEGER NOT NULL,' +
    '  last_post_at INTEGER NOT NULL,' +
    '  last_post_user_id INTEGER NOT NULL REFERENCES users(id),' +
    '  last_post_id INTEGER NOT NULL DEFAULT 0,' +
    '  first_post_id INTEGER NOT NULL DEFAULT 0,' +
    '  reply_count INTEGER NOT NULL DEFAULT 0,' +
    '  view_count INTEGER NOT NULL DEFAULT 0,' +
    '  score INTEGER NOT NULL DEFAULT 0,' +
    '  hot REAL NOT NULL DEFAULT 0,' +
    '  pinned INTEGER NOT NULL DEFAULT 0,' +
    '  locked INTEGER NOT NULL DEFAULT 0,' +
    '  solved_post_id INTEGER,' +
    '  deleted_at INTEGER' +
    ');' +
    'CREATE INDEX IF NOT EXISTS threads_category ON threads (category_id, deleted_at, last_post_at);' +
    'CREATE INDEX IF NOT EXISTS threads_hot ON threads (deleted_at, hot);' +
    'CREATE INDEX IF NOT EXISTS threads_user ON threads (user_id);' +

    'CREATE TABLE IF NOT EXISTS posts (' +
    '  id INTEGER PRIMARY KEY,' +
    '  thread_id INTEGER NOT NULL REFERENCES threads(id),' +
    '  user_id INTEGER NOT NULL REFERENCES users(id),' +
    '  reply_to_id INTEGER REFERENCES posts(id),' +
    '  number INTEGER NOT NULL,' +
    '  body TEXT NOT NULL,' +
    '  html TEXT NOT NULL,' +
    '  created_at INTEGER NOT NULL,' +
    '  edited_at INTEGER,' +
    '  edit_count INTEGER NOT NULL DEFAULT 0,' +
    '  score INTEGER NOT NULL DEFAULT 0,' +
    '  hidden_reason TEXT,' +
    '  deleted_at INTEGER,' +
    '  deleted_by INTEGER REFERENCES users(id)' +
    ');' +
    'CREATE INDEX IF NOT EXISTS posts_thread ON posts (thread_id, number);' +
    'CREATE INDEX IF NOT EXISTS posts_user ON posts (user_id, created_at);' +

    'CREATE TABLE IF NOT EXISTS post_revisions (' +
    '  id INTEGER PRIMARY KEY,' +
    '  post_id INTEGER NOT NULL REFERENCES posts(id),' +
    '  editor_id INTEGER NOT NULL REFERENCES users(id),' +
    '  body TEXT NOT NULL,' +
    '  reason TEXT NOT NULL DEFAULT '''',' +
    '  created_at INTEGER NOT NULL' +
    ');' +
    'CREATE INDEX IF NOT EXISTS revisions_post ON post_revisions (post_id, id);' +

    'CREATE TABLE IF NOT EXISTS votes (' +
    '  post_id INTEGER NOT NULL REFERENCES posts(id),' +
    '  user_id INTEGER NOT NULL REFERENCES users(id),' +
    '  value INTEGER NOT NULL CHECK (value IN (-1, 1)),' +
    '  created_at INTEGER NOT NULL,' +
    '  PRIMARY KEY (post_id, user_id)' +
    ');' +

    'CREATE TABLE IF NOT EXISTS reactions (' +
    '  post_id INTEGER NOT NULL REFERENCES posts(id),' +
    '  user_id INTEGER NOT NULL REFERENCES users(id),' +
    '  emoji TEXT NOT NULL,' +
    '  created_at INTEGER NOT NULL,' +
    '  PRIMARY KEY (post_id, user_id, emoji)' +
    ');' +

    'CREATE TABLE IF NOT EXISTS tags (' +
    '  id INTEGER PRIMARY KEY,' +
    '  name TEXT NOT NULL UNIQUE,' +
    '  description TEXT NOT NULL DEFAULT ''''' +
    ');' +
    'CREATE TABLE IF NOT EXISTS thread_tags (' +
    '  thread_id INTEGER NOT NULL REFERENCES threads(id),' +
    '  tag_id INTEGER NOT NULL REFERENCES tags(id),' +
    '  PRIMARY KEY (thread_id, tag_id)' +
    ');' +
    'CREATE INDEX IF NOT EXISTS thread_tags_tag ON thread_tags (tag_id);' +

    'CREATE TABLE IF NOT EXISTS polls (' +
    '  id INTEGER PRIMARY KEY,' +
    '  thread_id INTEGER NOT NULL UNIQUE REFERENCES threads(id),' +
    '  question TEXT NOT NULL,' +
    '  multiple INTEGER NOT NULL DEFAULT 0,' +
    '  closes_at INTEGER,' +
    '  closed INTEGER NOT NULL DEFAULT 0' +
    ');' +
    'CREATE TABLE IF NOT EXISTS poll_options (' +
    '  id INTEGER PRIMARY KEY,' +
    '  poll_id INTEGER NOT NULL REFERENCES polls(id),' +
    '  label TEXT NOT NULL,' +
    '  position INTEGER NOT NULL' +
    ');' +
    'CREATE TABLE IF NOT EXISTS poll_votes (' +
    '  poll_id INTEGER NOT NULL REFERENCES polls(id),' +
    '  option_id INTEGER NOT NULL REFERENCES poll_options(id),' +
    '  user_id INTEGER NOT NULL REFERENCES users(id),' +
    '  PRIMARY KEY (option_id, user_id)' +
    ');' +

    'CREATE TABLE IF NOT EXISTS bookmarks (' +
    '  user_id INTEGER NOT NULL REFERENCES users(id),' +
    '  post_id INTEGER NOT NULL REFERENCES posts(id),' +
    '  note TEXT NOT NULL DEFAULT '''',' +
    '  created_at INTEGER NOT NULL,' +
    '  PRIMARY KEY (user_id, post_id)' +
    ');' +

    'CREATE TABLE IF NOT EXISTS subscriptions (' +
    '  user_id INTEGER NOT NULL REFERENCES users(id),' +
    '  thread_id INTEGER NOT NULL REFERENCES threads(id),' +
    '  level TEXT NOT NULL CHECK (level IN (''watching'', ''tracking'', ''muted'')),' +
    '  PRIMARY KEY (user_id, thread_id)' +
    ');' +

    'CREATE TABLE IF NOT EXISTS thread_reads (' +
    '  user_id INTEGER NOT NULL REFERENCES users(id),' +
    '  thread_id INTEGER NOT NULL REFERENCES threads(id),' +
    '  last_number INTEGER NOT NULL,' +
    '  PRIMARY KEY (user_id, thread_id)' +
    ');' +

    'CREATE TABLE IF NOT EXISTS thread_views (' +
    '  thread_id INTEGER NOT NULL REFERENCES threads(id),' +
    '  viewer TEXT NOT NULL,' +
    '  PRIMARY KEY (thread_id, viewer)' +
    ');' +

    'CREATE TABLE IF NOT EXISTS notifications (' +
    '  id INTEGER PRIMARY KEY,' +
    '  user_id INTEGER NOT NULL REFERENCES users(id),' +
    '  type TEXT NOT NULL,' +
    '  actor_id INTEGER REFERENCES users(id),' +
    '  thread_id INTEGER REFERENCES threads(id),' +
    '  post_id INTEGER REFERENCES posts(id),' +
    '  detail TEXT NOT NULL DEFAULT '''',' +
    '  created_at INTEGER NOT NULL,' +
    '  read_at INTEGER' +
    ');' +
    'CREATE INDEX IF NOT EXISTS notifications_user ON notifications (user_id, read_at, id);' +

    'CREATE TABLE IF NOT EXISTS reputation_events (' +
    '  id INTEGER PRIMARY KEY,' +
    '  user_id INTEGER NOT NULL REFERENCES users(id),' +
    '  delta INTEGER NOT NULL,' +
    '  reason TEXT NOT NULL,' +
    '  post_id INTEGER REFERENCES posts(id),' +
    '  actor_id INTEGER REFERENCES users(id),' +
    '  created_at INTEGER NOT NULL' +
    ');' +
    'CREATE INDEX IF NOT EXISTS rep_user ON reputation_events (user_id, created_at);' +

    'CREATE TABLE IF NOT EXISTS badges (' +
    '  key TEXT PRIMARY KEY,' +
    '  name TEXT NOT NULL,' +
    '  description TEXT NOT NULL DEFAULT '''',' +
    '  tier TEXT NOT NULL DEFAULT ''bronze'',' +
    '  icon TEXT NOT NULL DEFAULT ''🏅''' +
    ');' +

    'CREATE TABLE IF NOT EXISTS user_badges (' +
    '  user_id INTEGER NOT NULL REFERENCES users(id),' +
    '  badge TEXT NOT NULL,' +
    '  awarded_at INTEGER NOT NULL,' +
    '  PRIMARY KEY (user_id, badge)' +
    ');' +

    'CREATE TABLE IF NOT EXISTS reports (' +
    '  id INTEGER PRIMARY KEY,' +
    '  post_id INTEGER NOT NULL REFERENCES posts(id),' +
    '  reporter_id INTEGER REFERENCES users(id),' +
    '  reason TEXT NOT NULL,' +
    '  detail TEXT NOT NULL DEFAULT '''',' +
    '  status TEXT NOT NULL DEFAULT ''open'' CHECK (status IN (''open'', ''actioned'', ''dismissed'')),' +
    '  resolved_by INTEGER REFERENCES users(id),' +
    '  resolved_at INTEGER,' +
    '  resolution TEXT NOT NULL DEFAULT '''',' +
    '  created_at INTEGER NOT NULL' +
    ');' +
    'CREATE INDEX IF NOT EXISTS reports_status ON reports (status, created_at);' +

    'CREATE TABLE IF NOT EXISTS mod_log (' +
    '  id INTEGER PRIMARY KEY,' +
    '  actor_id INTEGER REFERENCES users(id),' +
    '  action TEXT NOT NULL,' +
    '  target_type TEXT NOT NULL,' +
    '  target_id INTEGER NOT NULL,' +
    '  detail TEXT NOT NULL DEFAULT '''',' +
    '  created_at INTEGER NOT NULL' +
    ');' +

    'CREATE TABLE IF NOT EXISTS conversations (' +
    '  id INTEGER PRIMARY KEY,' +
    '  subject TEXT NOT NULL,' +
    '  created_by INTEGER NOT NULL REFERENCES users(id),' +
    '  created_at INTEGER NOT NULL,' +
    '  last_message_at INTEGER NOT NULL' +
    ');' +
    'CREATE TABLE IF NOT EXISTS conversation_members (' +
    '  conversation_id INTEGER NOT NULL REFERENCES conversations(id),' +
    '  user_id INTEGER NOT NULL REFERENCES users(id),' +
    '  last_read_id INTEGER NOT NULL DEFAULT 0,' +
    '  PRIMARY KEY (conversation_id, user_id)' +
    ');' +
    'CREATE TABLE IF NOT EXISTS messages (' +
    '  id INTEGER PRIMARY KEY,' +
    '  conversation_id INTEGER NOT NULL REFERENCES conversations(id),' +
    '  user_id INTEGER NOT NULL REFERENCES users(id),' +
    '  body TEXT NOT NULL,' +
    '  html TEXT NOT NULL,' +
    '  created_at INTEGER NOT NULL' +
    ');' +
    'CREATE INDEX IF NOT EXISTS messages_conversation ON messages (conversation_id, id);'
  );

  try
    DbExec(
      'CREATE VIRTUAL TABLE IF NOT EXISTS search_index USING fts5(' +
      '  title, body, author UNINDEXED, kind UNINDEXED, post_id UNINDEXED, thread_id UNINDEXED,' +
      '  tokenize = ''porter unicode61 remove_diacritics 2''' +
      ');'
    );
  except
    // FTS5 unavailable — search falls back to LIKE
  end;
end;

procedure SeedForum;
var
  NowTs, Cid, Cid2, SpamPostId, PollId: Int64;
  PwdHash: AnsiString;
  U, C: TLynVal;
  AllIds: array[0..9] of Int64;
  BadgeCat: TLynVal;
  BIdx: SizeInt;
  BPair: TLynPair;
  T0Ids, T1Ids, T2Ids, T3Ids, T4Ids, T5Ids, T6Ids, T7Ids, T8Ids, T9Ids,
  T10Ids, T11Ids, T12Ids, T13Ids, T14Ids, T15Ids: array of Int64;
  PollOpts: TLynVal;
  SpamRes: TLynVal;
  K, PickIdx: Integer;

  function AddUser(const Name, Display, Role: AnsiString; DaysAgo: Integer; const Bio, Loc: AnsiString): Int64;
  begin
    Result := CreateUser(Name, Display, Name + '@agora.test', DEMO_PASSWORD, Role, NowTs - Int64(DaysAgo) * 86400, PwdHash);
    DbExec('UPDATE users SET bio = ?, location = ? WHERE id = ?', [LynStr(Bio), LynStr(Loc), LynInt(Result)]);
    U[Name] := LynInt(Result);
  end;

  function AddCat(const Slug, ParentSlug, Name, Desc, Color: AnsiString; PosVal, MinTrust, StaffOnly, Qa: Integer): Int64;
  var
    ParVal: TLynVal;
  begin
    if ParentSlug <> '' then ParVal := LynInt(C.GetInt(ParentSlug)) else ParVal := LynNull;
    Result := DbInsert(
      'INSERT INTO categories (parent_id, slug, name, description, color, position, min_trust_to_post, staff_only, qa) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)',
      [ParVal, LynStr(Slug), LynStr(Name), LynStr(Desc), LynStr(Color), LynInt(PosVal), LynInt(MinTrust), LynInt(StaffOnly), LynInt(Qa)]
    );
    C[Slug] := LynInt(Result);
  end;

  procedure AddTag(const Name, Desc: AnsiString);
  begin
    DbExec('INSERT OR IGNORE INTO tags (name, description) VALUES (?, ?)', [LynStr(Name), LynStr(Desc)]);
  end;

  procedure SeedVotes(PostId: Int64; Quality: Integer);
  var
    AuthorId, PostedAt, VoterId, VoteAt: Int64;
    VI, TargetCnt, Added, ValToCast: Integer;
    Emojis: TLynVal;
  begin
    AuthorId := DbScalar('SELECT user_id FROM posts WHERE id = ?', [LynInt(PostId)]).AsInt(0);
    PostedAt := DbScalar('SELECT created_at FROM posts WHERE id = ?', [LynInt(PostId)]).AsInt(NowTs);
    TargetCnt := Abs(Quality);
    if TargetCnt > 8 then TargetCnt := 8;
    if Quality < 0 then ValToCast := -1 else ValToCast := 1;
    Added := 0;
    for VI := 0 to 8 do // skip index 9 (dealsdaily)
    begin
      VoterId := AllIds[(VI + Integer(PostId)) mod 9];
      if VoterId = AuthorId then Continue;
      VoteAt := PostedAt + 1800 + Int64(Added) * 2400;
      if VoteAt > NowTs - 30 then VoteAt := NowTs - 30;
      VotePost(UserById(VoterId), PostId, ValToCast, VoteAt);
      Inc(Added);
      if Added >= TargetCnt then Break;
    end;
    if (Quality >= 4) and ((PostId mod 2) = 0) then
    begin
      Emojis := ForumReactions;
      for VI := 0 to 2 do
      begin
        VoterId := AllIds[(VI + Integer(PostId) + 2) mod 9];
        if VoterId = AuthorId then Continue;
        VoteAt := PostedAt + 3600;
        if VoteAt > NowTs - 30 then VoteAt := NowTs - 30;
        ToggleReaction(UserById(VoterId), PostId, Emojis.At[(VI + Integer(PostId)) mod 5].AsStr, VoteAt);
      end;
    end;
  end;

  procedure FinalizeThread(ThreadId: Int64; const PostIds: array of Int64; const Qualities: array of Integer; Views: Integer; Pinned, Locked: Boolean; SolvedIdx: Integer; const SolvedBy: AnsiString);
  var
    I, QVal, RIdx: Integer;
    StartTs, SolAt: Int64;
  begin
    for I := 0 to High(PostIds) do
    begin
      if I <= High(Qualities) then QVal := Qualities[I]
      else if I = 0 then QVal := 4 else QVal := 2;
      SeedVotes(PostIds[I], QVal);
    end;
    if (SolvedIdx >= 1) and (SolvedIdx <= High(PostIds)) then
    begin
      StartTs := DbScalar('SELECT created_at FROM threads WHERE id = ?', [LynInt(ThreadId)]).AsInt(NowTs);
      SolAt := StartTs + 86400;
      if SolAt > NowTs - 30 then SolAt := NowTs - 30;
      ToggleSolution(UserById(U.GetInt(SolvedBy)), PostIds[SolvedIdx], SolAt);
    end;
    DbExec('UPDATE threads SET view_count = ?, pinned = ?, locked = ? WHERE id = ?',
      [LynInt(Views), LynInt(Ord(Pinned)), LynInt(Ord(Locked)), LynInt(ThreadId)]);
    RecomputeHot(ThreadId);
    for RIdx := 0 to 8 do
      if ((RIdx + Integer(ThreadId)) mod 4) <> 0 then
        DbExec('INSERT OR REPLACE INTO thread_reads (user_id, thread_id, last_number) VALUES (?, ?, ?)',
          [LynInt(AllIds[RIdx]), LynInt(ThreadId), LynInt(Length(PostIds))]);
  end;

  function StartSeedThread(const CatSlug, ByUser: AnsiString; DaysAgo: Double; const Title, Body: AnsiString; const Tags: array of AnsiString; const Poll: TLynVal): TLynVal;
  var
    TagsArr: TLynVal;
    I: Integer;
    AtTs: Int64;
  begin
    TagsArr := LynArr;
    for I := 0 to High(Tags) do TagsArr.Push(LynStr(Tags[I]));
    AtTs := NowTs - Round(DaysAgo * 86400.0);
    Result := CreateThread(UserById(U.GetInt(ByUser)), C.GetInt(CatSlug), Title, Body, TagsArr, Poll, AtTs);
  end;

  function AddSeedReply(ThreadId: Int64; StartTs: Int64; HoursAfter: Integer; const ByUser, Body: AnsiString; ReplyToId: Int64 = 0): Int64;
  var
    AtTs: Int64;
  begin
    AtTs := StartTs + Int64(HoursAfter) * 3600;
    if AtTs > NowTs - 60 then AtTs := NowTs - 60;
    Result := CreatePost(UserById(U.GetInt(ByUser)), ThreadId, Body, ReplyToId, AtTs).GetInt('postId');
  end;

var
  R: TLynVal;
  StartTs: Int64;
begin
  NowTs := UnixNow;
  PwdHash := LynHashPassword(LynDemoPassword(DEMO_PASSWORD));
  U := LynObj;
  C := LynObj;

  LynDbInstance.BeginTx;
  try
    // Seed badges catalog table
    BadgeCat := BadgeCatalog;
    for BIdx := 0 to BadgeCat.Len - 1 do
    begin
      BPair := LynPairAt(BadgeCat, BIdx);
      DbExec('INSERT OR IGNORE INTO badges (key, name, description, tier, icon) VALUES (?, ?, ?, ?, ?)', [
        LynStr(BPair.Key),
        LynStr(BPair.Val.GetStr('name')),
        LynStr(BPair.Val.GetStr('description')),
        LynStr(BPair.Val.GetStr('tier')),
        LynStr(BPair.Val.GetStr('icon'))
      ]);
    end;

    // 10 Agora members
    AllIds[0] := AddUser('ada', 'Ada Okafor', 'admin', 400, 'Runs Agora. Backend engineer, SQLite enthusiast, occasional potter.', 'Lagos');
    AllIds[1] := AddUser('mira', 'Mira Castellanos', 'moderator', 380, 'Moderator. Frontend and accessibility. Ask me about focus management.', 'Valencia');
    AllIds[2] := AddUser('tomas', 'Tomás Ferreira', 'member', 360, 'Systems & web engineer. Now mostly queues, caches, Lyn and SQLite.', 'Porto');
    AllIds[3] := AddUser('priya', 'Priya Raman', 'member', 340, 'Data engineer. Postgres by day, SQLite by night.', 'Bengaluru');
    AllIds[4] := AddUser('kenji', 'Kenji Watanabe', 'member', 300, 'Design systems and CSS that behaves.', 'Osaka');
    AllIds[5] := AddUser('sam', 'Sam Delaney', 'member', 250, 'Bootcamp grad, first dev job. Asking lots of questions.', 'Dublin');
    AllIds[6] := AddUser('noor', 'Noor Haddad', 'member', 220, 'SRE. I break things on purpose so they don''t break by accident.', 'Amman');
    AllIds[7] := AddUser('zoe', 'Zoe Lindqvist', 'member', 120, 'Indie hacker. Shipping a habit tracker nobody asked for.', 'Malmö');
    AllIds[8] := AddUser('felix', 'Felix Brandt', 'member', 12, '', 'Hamburg');
    AllIds[9] := AddUser('dealsdaily', 'Cheap Deals', 'member', 10, '', '');

    // 12 Agora categories
    AddCat('announcements', '', 'Announcements', 'News about Agora itself.', '#dc2626', 0, 4, 0, 0);
    AddCat('help', '', 'Help & Questions', 'Stuck? Ask here. Mark the answer that solved it.', '#2563eb', 1, 0, 0, 1);
    AddCat('backend', 'help', 'Backend & Systems', 'Servers, frameworks, queues, APIs.', '#7c3aed', 0, 0, 0, 1);
    AddCat('frontend', 'help', 'Frontend', 'HTML, CSS, JavaScript and accessibility.', '#db2777', 1, 0, 0, 1);
    AddCat('databases', 'help', 'Databases', 'SQL, indexing, migrations, data modelling.', '#0891b2', 2, 0, 0, 1);
    AddCat('devops', 'help', 'DevOps', 'Deploys, containers, monitoring, incidents.', '#ea580c', 3, 0, 0, 1);
    AddCat('show', '', 'Show & Tell', 'Share what you built and get feedback.', '#16a34a', 2, 1, 0, 0);
    AddCat('discussion', '', 'Discussion', 'Opinions, careers, industry talk.', '#ca8a04', 3, 0, 0, 0);
    AddCat('careers', 'discussion', 'Careers', 'Interviews, salaries, growing as an engineer.', '#9333ea', 0, 0, 0, 0);
    AddCat('off-topic', 'discussion', 'Off-topic', 'Anything else. Be kind.', '#64748b', 1, 0, 0, 0);
    AddCat('meta', '', 'Meta', 'Feedback about this forum.', '#475569', 4, 0, 0, 0);
    AddCat('staff', '', 'Staff Lounge', 'Private to moderators and admins.', '#111827', 5, 4, 1, 0);

    // 11 tags
    AddTag('lyn', 'Server-first reactive JSX framework');
    AddTag('php', 'The language');
    AddTag('sqlite', 'The embedded database');
    AddTag('postgres', 'PostgreSQL');
    AddTag('css', 'Styling the web');
    AddTag('accessibility', 'Making things usable by everyone');
    AddTag('performance', 'Making things fast');
    AddTag('security', 'Keeping things safe');
    AddTag('career', 'Jobs and growth');
    AddTag('testing', 'Automated tests');
    AddTag('docker', 'Containers');

    // Thread 0: Welcome to Agora (pinned)
    StartTs := NowTs - 42 * 86400;
    R := StartSeedThread('announcements', 'ada', 42, 'Welcome to Agora: how this forum works',
      'Welcome! Agora is a community forum built with **Lyn** — server-rendered pages with tiny reactive islands. A few things that make it work:' + #10#10 +
      '### Trust levels' + #10 +
      'Everyone starts at **New**. As you post and people find your posts useful you move up, and more features unlock:' + #10#10 +
      '| Level | How | Unlocks |' + #10 +
      '| --- | --- | --- |' + #10 +
      '| 0 New | Sign up | Posting (slowly), reactions, up-votes |' + #10 +
      '| 1 Basic | 3 posts | Flags, private messages, polls |' + #10 +
      '| 2 Member | 15 posts, 50 rep | Down-votes, faster posting |' + #10 +
      '| 3 Regular | 50 posts, 250 rep | Your flags hide posts at once |' + #10#10 +
      '### Questions and answers' + #10 +
      'In the **Help** categories, the person who asked can mark the reply that solved it. That reply gets pinned under the question and its author gets +15 reputation.' + #10#10 +
      '### Formatting' + #10 +
      'Markdown works: `code`, **bold**, *italic*, > quotes, lists, tables, ```fenced code```, ||spoilers|| and :tada: emoji. Mention someone with @mira and they''ll be notified.' + #10#10 +
      'Be kind, be specific, and search before you ask. :wave:',
      ['lyn'], LynNull);
    SetLength(T0Ids, 4);
    T0Ids[0] := R.GetInt('postId');
    T0Ids[1] := AddSeedReply(R.GetInt('threadId'), StartTs, 3, 'mira', 'Thanks Ada! One tip from the moderators: if you see something that breaks the rules, **flag it** rather than replying to it. Flags from Regulars hide a post immediately while we take a look.');
    T0Ids[2] := AddSeedReply(R.GetInt('threadId'), StartTs, 30, 'sam', 'Just joined. Is there a way to get notified about every reply in one thread but not others?');
    T0Ids[3] := AddSeedReply(R.GetInt('threadId'), StartTs, 31, 'ada', 'Yes: use the bell button at the top of the thread. **Watching** notifies you of every post, **Tracking** shows an unread count, **Muted** hides it from your notifications entirely (except direct @mentions).', T0Ids[2]);
    FinalizeThread(R.GetInt('threadId'), T0Ids, [6, 4, 2, 5], 412, True, False, -1, '');
    ModLog(U.GetInt('ada'), 'update_thread', 'thread', R.GetInt('threadId'), 'pinned', NowTs - 30 * 86400);

    // Thread 1: SQLite job queue (solved)
    StartTs := NowTs - 6 * 86400;
    R := StartSeedThread('backend', 'sam', 6, 'Job queue table gets slower every week, polling query takes 800 ms',
      'We run a small job queue in SQLite (yes, I know). Workers poll every second with:' + #10#10 +
      '```sql' + #10 +
      'SELECT * FROM jobs' + #10 +
      'WHERE status = ''pending'' AND run_at <= :now' + #10 +
      'ORDER BY priority DESC, run_at' + #10 +
      'LIMIT 10;' + #10 +
      '```' + #10#10 +
      'The table has about 2 million rows now, nearly all `done`. The query started at ~5 ms and is now 800 ms. There''s an index on `status`. What am I missing?',
      ['php', 'performance', 'sqlite'], LynNull);
    SetLength(T1Ids, 6);
    T1Ids[0] := R.GetInt('postId');
    T1Ids[1] := AddSeedReply(R.GetInt('threadId'), StartTs, 2, 'priya', 'An index on `status` alone is almost useless when 99.9% of rows share one value... wait, no, it''s the opposite here: `pending` is rare, so it *should* be selective. Can you post `EXPLAIN QUERY PLAN`?');
    T1Ids[2] := AddSeedReply(R.GetInt('threadId'), StartTs, 3, 'sam', '```' + #10 + 'QUERY PLAN' + #10 + '`--SCAN jobs USING INDEX jobs_status' + #10 + '   `--USE TEMP B-TREE FOR ORDER BY' + #10 + '```' + #10#10 + 'So it''s using the index at least?', T1Ids[1]);
    T1Ids[3] := AddSeedReply(R.GetInt('threadId'), StartTs, 5, 'noor', 'Are you ever deleting `done` jobs? 2M rows of history in the hot table is going to hurt everything, not just this query. Move them to `jobs_archive` nightly.');
    T1Ids[4] := AddSeedReply(R.GetInt('threadId'), StartTs, 8, 'tomas',
      'Two things are going on.' + #10#10 +
      '1. **The temp B-tree.** SQLite finds the pending rows via `jobs_status`, then has to sort them. Make the index match the whole query so it can walk it in order and stop after 10:' + #10#10 +
      '```sql' + #10 + 'CREATE INDEX jobs_ready ON jobs (status, priority DESC, run_at);' + #10 + '```' + #10#10 +
      '2. **A partial index is even better** here, because you only ever poll pending jobs:' + #10#10 +
      '```sql' + #10 + 'CREATE INDEX jobs_pending ON jobs (priority DESC, run_at) WHERE status = ''pending'';' + #10 + '```' + #10#10 +
      'It stays tiny no matter how much history you keep. With that, the plan becomes `SEARCH jobs USING INDEX jobs_pending` and no temp B-tree. I''d still do what @noor says and archive old rows.' + #10#10 +
      'Also run `ANALYZE` once after creating it so the planner has statistics.', T1Ids[1]);
    T1Ids[5] := AddSeedReply(R.GetInt('threadId'), StartTs, 26, 'sam', 'The partial index did it: **800 ms → 0.4 ms**. :tada: And we''re archiving now. Thank you all, marking Tomás''s answer.', T1Ids[4]);
    FinalizeThread(R.GetInt('threadId'), T1Ids, [5, 3, 1, 4, 8, 2], 148, False, False, 4, 'sam');

    // Thread 2: Covering indexes (solved + revision history)
    StartTs := NowTs - 21 * 86400;
    R := StartSeedThread('databases', 'priya', 21, 'Covering indexes in SQLite: when does the planner actually use them?',
      'I keep reading that SQLite will answer a query from the index alone if the index has every column the query needs. In my tests it sometimes still reads the table. What are the rules?' + #10#10 +
      '```sql' + #10 + 'CREATE INDEX posts_user ON posts (user_id, created_at);' + #10 + 'SELECT id, created_at FROM posts WHERE user_id = ? ORDER BY created_at DESC LIMIT 20;' + #10 + '```',
      ['sqlite', 'performance'], LynNull);
    SetLength(T2Ids, 3);
    T2Ids[0] := R.GetInt('postId');
    T2Ids[1] := AddSeedReply(R.GetInt('threadId'), StartTs, 5, 'tomas',
      'Use a covering index. Add an index on `(user_id, created_at)` and SQLite can answer the query without touching the table.' + #10#10 +
      'Your query also selects `id`, which is the rowid, and every index entry already stores the rowid, so `posts_user` *does* cover this query. `EXPLAIN QUERY PLAN` should say `USING COVERING INDEX posts_user`. If you add `body` to the select list, it can''t cover it any more.');
    T2Ids[2] := AddSeedReply(R.GetInt('threadId'), StartTs, 9, 'priya', 'You''re right, it says `COVERING INDEX` now. My earlier test selected `*` without me noticing. Thanks!', T2Ids[1]);
    FinalizeThread(R.GetInt('threadId'), T2Ids, [6, 8, 3], 94, False, False, 1, 'priya');
    // Revision history on T2Ids[1]
    DbExec('INSERT INTO post_revisions (post_id, editor_id, body, reason, created_at) VALUES (?, ?, ?, ?, ?)', [
      LynInt(T2Ids[1]), LynInt(U.GetInt('tomas')),
      LynStr('Use a covering index. Add an index on (user_id, created_at) and SQLite can answer the query without touching the table.'),
      LynStr('Added EXPLAIN output'), LynInt(NowTs - 20 * 86400)
    ]);
    DbExec('UPDATE posts SET edited_at = ?, edit_count = 1 WHERE id = ?', [LynInt(NowTs - 20 * 86400), LynInt(T2Ids[1])]);

    // Thread 3: Focus outline Safari (solved)
    StartTs := NowTs - 15 * 86400;
    R := StartSeedThread('frontend', 'kenji', 15, 'Focus outline disappears on buttons inside a dialog in Safari',
      'I have a custom dialog (`<dialog>` element, opened with `showModal()`). Keyboard focus moves into it fine, but the focus ring is invisible on the buttons, only in Safari. Outside the dialog it''s fine. I''m using `:focus-visible { outline: 2px solid var(--ring) }`.',
      ['css', 'accessibility'], LynNull);
    SetLength(T3Ids, 4);
    T3Ids[0] := R.GetInt('postId');
    T3Ids[1] := AddSeedReply(R.GetInt('threadId'), StartTs, 1, 'zoe', 'Is `--ring` defined on `:root`? `<dialog>` in the top layer still inherits custom properties, so that shouldn''t be it... :thinking:');
    T3Ids[2] := AddSeedReply(R.GetInt('threadId'), StartTs, 2, 'mira',
      'This is the `::backdrop` + `overflow` combination. Check whether the dialog has `overflow: hidden` and the outline is drawn *outside* the button''s box: Safari clips it at the dialog edge when the buttons sit flush with the padding box.' + #10#10 +
      'Two fixes, pick one:' + #10#10 +
      '```css' + #10 + 'dialog :focus-visible { outline-offset: -2px; }' + #10 + '/* or */' + #10 + 'dialog { overflow: visible; }' + #10 + '```' + #10#10 +
      'And please keep a visible focus style no matter what: it''s WCAG 2.4.7.');
    T3Ids[3] := AddSeedReply(R.GetInt('threadId'), StartTs, 4, 'kenji', '`outline-offset: -2px` fixed it. I had `overflow: hidden` for the rounded corners. Thanks @mira!', T3Ids[2]);
    FinalizeThread(R.GetInt('threadId'), T3Ids, [4, 2, 7, 1], 76, False, False, 2, 'kenji');

    // Thread 4: Show & Tell — Streaky with Lyn
    StartTs := NowTs - 3 * 86400;
    R := StartSeedThread('show', 'zoe', 3, 'I shipped a habit tracker with a 9 KB frontend using Lyn. Here is how',
      'After two rewrites in heavy frameworks I rebuilt **Streaky** with **Lyn** — server-rendered pages and tiny islands of interactivity. Numbers:' + #10#10 +
      '- First load: **9 KB** of JavaScript (gzipped), most of it the Lyn runtime' + #10 +
      '- Time to interactive on a low-end phone: 0.6 s' + #10 +
      '- One SQLite file, backed up with `sqlite3 .backup` every hour' + #10#10 +
      'What I''d do differently: start with the database schema, not the UI. Happy to answer questions!',
      ['lyn', 'sqlite'], LynNull);
    SetLength(T4Ids, 6);
    T4Ids[0] := R.GetInt('postId');
    T4Ids[1] := AddSeedReply(R.GetInt('threadId'), StartTs, 2, 'kenji', 'Love this. What do you do for the streak calendar? That looks like it''d need a lot of client-side rendering.');
    T4Ids[2] := AddSeedReply(R.GetInt('threadId'), StartTs, 3, 'zoe', 'It''s just server-rendered SVG! 365 `<rect>`s. Only the "mark today" button is interactive.', T4Ids[1]);
    T4Ids[3] := AddSeedReply(R.GetInt('threadId'), StartTs, 7, 'tomas', 'How do you handle the hourly backup while writes are happening? WAL mode?');
    T4Ids[4] := AddSeedReply(R.GetInt('threadId'), StartTs, 8, 'zoe', 'Yes, WAL, and `.backup` uses the online backup API so it''s consistent. Restore-tested monthly (learned that one the hard way).', T4Ids[3]);
    T4Ids[5] := AddSeedReply(R.GetInt('threadId'), StartTs, 30, 'felix', 'This is really cool. I''m new here, is the source on GitHub?');
    FinalizeThread(R.GetInt('threadId'), T4Ids, [8, 3, 2, 4, 3, 1], 132, False, False, -1, '');

    // Thread 5: Poll — how did you land your current role?
    StartTs := NowTs - 9 * 86400;
    R := StartSeedThread('careers', 'noor', 9, 'Poll: how did you land your current role?',
      'Curious how people here actually got hired. In my circles it''s almost all referrals, but I suspect that''s survivorship bias. Vote in the poll and share stories below if you like.',
      ['career'],
      LynObj([
        LynStr('question'), LynStr('How did you get your current job?'),
        LynStr('options'), LynArr([
          LynStr('Applied cold'),
          LynStr('Referral from someone I know'),
          LynStr('Recruiter reached out'),
          LynStr('Internal move'),
          LynStr('Freelance turned full-time')
        ]),
        LynStr('multiple'), LynBool(False),
        LynStr('days'), LynInt(0)
      ]));
    SetLength(T5Ids, 7);
    T5Ids[0] := R.GetInt('postId');
    T5Ids[1] := AddSeedReply(R.GetInt('threadId'), StartTs, 2, 'tomas', 'Referral, every time for the last 12 years. Cold applications never got me past the first screen, even with a decent CV.');
    T5Ids[2] := AddSeedReply(R.GetInt('threadId'), StartTs, 4, 'sam', 'Cold applied! 140 applications, 9 interviews, 1 offer. It works, it''s just a numbers game.');
    T5Ids[3] := AddSeedReply(R.GetInt('threadId'), StartTs, 6, 'priya', 'Recruiter, but only because of a conference talk I gave. Public work is a referral that scales.');
    T5Ids[4] := AddSeedReply(R.GetInt('threadId'), StartTs, 9, 'dealsdaily', 'Honestly if you''re still applying cold in 2026 you''re doing it wrong and wasting everyone''s time, just stop.');
    T5Ids[5] := AddSeedReply(R.GetInt('threadId'), StartTs, 11, 'ada', '@sam 140 applications takes real persistence. Congratulations on the offer, and thanks for sharing the real numbers, it helps people who are in the middle of it.', T5Ids[2]);
    T5Ids[6] := AddSeedReply(R.GetInt('threadId'), StartTs, 20, 'kenji', 'Internal move from support to frontend. Underrated path!');
    FinalizeThread(R.GetInt('threadId'), T5Ids, [6, 4, 3, 2, -3, 5, 2], 184, False, False, -1, '');
    PollId := DbScalar('SELECT id FROM polls WHERE thread_id = ?', [LynInt(R.GetInt('threadId'))]).AsInt(0);
    PollOpts := DbQuery('SELECT id FROM poll_options WHERE poll_id = ? ORDER BY position', [LynInt(PollId)]);
    if PollOpts.Len >= 5 then
      for K := 0 to 9 do
      begin
        case K of
          0, 1, 4, 7: PickIdx := 1;
          2, 5: PickIdx := 0;
          3, 9: PickIdx := 2;
          6: PickIdx := 3;
        else
          PickIdx := 4;
        end;
        DbExec('INSERT OR IGNORE INTO poll_votes (poll_id, option_id, user_id) VALUES (?, ?, ?)',
          [LynInt(PollId), LynInt(PollOpts.At[PickIdx].GetInt('id')), LynInt(AllIds[K])]);
      end;

    // Thread 6: Docker container exits
    StartTs := NowTs - Round(1.5 * 86400);
    R := StartSeedThread('devops', 'felix', 1.5, 'Docker container exits immediately with code 0, no logs',
      'My image builds fine but `docker run myapp` exits right away with status 0 and `docker logs` is empty. The Dockerfile ends with:' + #10#10 +
      '```dockerfile' + #10 + 'CMD ["lynpa", "serve", "--host", "0.0.0.0", "--port", "8080"] &' + #10 + '```' + #10#10 + 'Any idea?',
      ['docker'], LynNull);
    SetLength(T6Ids, 2);
    T6Ids[0] := R.GetInt('postId');
    T6Ids[1] := AddSeedReply(R.GetInt('threadId'), StartTs, 1, 'noor', 'That trailing `&` is the problem: it''s not valid in the exec form, so Docker falls back to shell form and backgrounds the server! Remove the `&` so the server stays PID 1 in the foreground.');
    FinalizeThread(R.GetInt('threadId'), T6Ids, [2, 3], 38, False, False, -1, '');

    // Thread 7: Password hashing PSA
    StartTs := NowTs - 12 * 86400;
    R := StartSeedThread('backend', 'tomas', 12, 'PSA: password hashing and long passwords (bcrypt truncates at 72 bytes)',
      'Reminder that `PASSWORD_BCRYPT` only uses the first **72 bytes** of the password. Two passwords that share their first 72 bytes verify against each other''s hash.' + #10#10 +
      'Options:' + #10#10 +
      '1. Use PBKDF2-SHA256 or Argon2id so the full password is always hashed.' + #10 +
      '2. Pre-hash with HMAC + Base64 if you must keep bcrypt.' + #10 +
      '3. Limit passwords to 72 bytes and say so.',
      ['security'], LynNull);
    SetLength(T7Ids, 4);
    T7Ids[0] := R.GetInt('postId');
    T7Ids[1] := AddSeedReply(R.GetInt('threadId'), StartTs, 3, 'priya', 'Good one. Worth adding: checking hash strength on login lets you migrate existing hashes gradually.');
    T7Ids[2] := AddSeedReply(R.GetInt('threadId'), StartTs, 5, 'ada', 'Agora uses PBKDF2-SHA256 with constant-time comparison natively via Lyn Pascal. :sweat_smile:', T7Ids[1]);
    T7Ids[3] := AddSeedReply(R.GetInt('threadId'), StartTs, 9, 'noor', 'And rate-limit the login endpoint. The best hash doesn''t help if someone can try 10k passwords a second against it.');
    FinalizeThread(R.GetInt('threadId'), T7Ids, [7, 5, 6, 3], 122, False, False, -1, '');

    // Thread 8: Off-topic desk setup
    StartTs := NowTs - 4 * 86400;
    R := StartSeedThread('off-topic', 'kenji', 4, 'What is on your desk right now? (setup thread)',
      'Post your setup! Mine: a 14" laptop on a cardboard box, a split keyboard I''m still slow on, and a plant that is clearly dying. :coffee:',
      [], LynNull);
    SetLength(T8Ids, 5);
    T8Ids[0] := R.GetInt('postId');
    T8Ids[1] := AddSeedReply(R.GetInt('threadId'), StartTs, 1, 'zoe', 'A standing desk I never stand at and three monitors, one of which shows only Slack. ||The plant is plastic.||');
    T8Ids[2] := AddSeedReply(R.GetInt('threadId'), StartTs, 2, 'sam', 'Kitchen table. One monitor borrowed from my flatmate.');
    T8Ids[3] := AddSeedReply(R.GetInt('threadId'), StartTs, 5, 'noor', 'Two laptops (work + personal), a pager-duty phone face down, and a rubber duck named Incident.');
    T8Ids[4] := AddSeedReply(R.GetInt('threadId'), StartTs, 9, 'mira', 'A screen reader running at 400 words per minute because I test with it daily. Highly recommend everyone tries it for an hour.');
    FinalizeThread(R.GetInt('threadId'), T8Ids, [3, 2, 2, 2, 3], 85, False, False, -1, '');

    // Thread 9: Meta search operators
    StartTs := NowTs - 7 * 86400;
    R := StartSeedThread('meta', 'priya', 7, 'Feature request: search operators like author: and is:solved',
      'Would love to filter search results by author and by solved state. Something like `author:tomas is:solved sqlite`.',
      [], LynNull);
    SetLength(T9Ids, 3);
    T9Ids[0] := R.GetInt('postId');
    T9Ids[1] := AddSeedReply(R.GetInt('threadId'), StartTs, 20, 'ada',
      'Done! :rocket: Search now understands:' + #10#10 +
      '- `author:name`, `tag:name`, `in:category`' + #10 +
      '- `is:solved`, `is:unsolved`, `is:unanswered`, `is:thread`' + #10 +
      '- `after:2026-11-01`' + #10 +
      '- `"exact phrases"`, `-excluded` words and `prefix*`' + #10#10 +
      'Results are ranked by relevance (titles count six times more than bodies) and the matching words are highlighted.');
    T9Ids[2] := AddSeedReply(R.GetInt('threadId'), StartTs, 22, 'priya', 'Wow, that was fast. `author:tomas is:solved index` gives exactly what I wanted. Thanks!', T9Ids[1]);
    FinalizeThread(R.GetInt('threadId'), T9Ids, [5, 4, 2], 64, False, False, -1, '');

    // Thread 10: Unanswered accessibility question
    StartTs := NowTs - Round(0.6 * 86400);
    R := StartSeedThread('frontend', 'sam', 0.6, 'Should icon-only buttons have aria-label or visually hidden text?',
      'I have a row of icon buttons (edit, delete, share). Is `aria-label` enough, or should I put visually hidden text inside? Is one better for translation?',
      ['accessibility'], LynNull);
    SetLength(T10Ids, 1);
    T10Ids[0] := R.GetInt('postId');
    FinalizeThread(R.GetInt('threadId'), T10Ids, [2], 19, False, False, -1, '');

    // Thread 11: Postgres VACUUM
    StartTs := NowTs - 2 * 86400;
    R := StartSeedThread('databases', 'noor', 2, 'Postgres: VACUUM not reclaiming space after big DELETE',
      'Deleted 40M rows from an events table, ran `VACUUM`, and the table is the same size on disk. `VACUUM FULL` locks the table for too long in production. What are my options?',
      ['postgres', 'performance'], LynNull);
    SetLength(T11Ids, 3);
    T11Ids[0] := R.GetInt('postId');
    T11Ids[1] := AddSeedReply(R.GetInt('threadId'), StartTs, 2, 'priya', 'Plain `VACUUM` marks the space reusable but only returns it to the OS when the free pages are at the end of the file. Look at `pg_repack`: it rebuilds the table online with only a brief lock at the end.');
    T11Ids[2] := AddSeedReply(R.GetInt('threadId'), StartTs, 6, 'tomas', 'And for next time: partition by month and `DROP` old partitions instead of `DELETE`. Instant and no bloat.', T11Ids[1]);
    FinalizeThread(R.GetInt('threadId'), T11Ids, [4, 3, 2], 54, False, False, -1, '');

    // Thread 12: Testing clock
    StartTs := NowTs - Round(0.3 * 86400);
    R := StartSeedThread('backend', 'felix', 0.3, 'How do you test code that calls Now() everywhere?',
      'Half my functions call `Now()` or `DateTimeToUnix()`. Tests for "expires after 24 hours" are flaky. What''s the cleanest way to make time deterministic?',
      ['testing'], LynNull);
    SetLength(T12Ids, 2);
    T12Ids[0] := R.GetInt('postId');
    T12Ids[1] := AddSeedReply(R.GetInt('threadId'), StartTs, 1, 'tomas', 'Inject a clock function or pass `AtTs: Int64` as an optional parameter with a default of `UnixNow`. Production uses real time, tests pass a frozen timestamp you can advance by 25 hours.');
    FinalizeThread(R.GetInt('threadId'), T12Ids, [1, 2], 24, False, False, -1, '');

    // Thread 13: Staff Lounge
    StartTs := NowTs - 5 * 86400;
    R := StartSeedThread('staff', 'mira', 5, 'New spam pattern: hosting "deals" from fresh accounts',
      'Seeing a wave of hosting ads from accounts created the same day. The watched-word list catches most of them. Proposal: add "premium hosting" to the list too. Thoughts?',
      [], LynNull);
    SetLength(T13Ids, 2);
    T13Ids[0] := R.GetInt('postId');
    T13Ids[1] := AddSeedReply(R.GetInt('threadId'), StartTs, 2, 'ada', 'Agreed, and let''s keep the 2-link limit for new accounts. It''s doing most of the work.');
    FinalizeThread(R.GetInt('threadId'), T13Ids, [2, 2], 14, False, False, -1, '');

    // Thread 14: Color palette generator
    StartTs := NowTs - 18 * 86400;
    R := StartSeedThread('show', 'kenji', 18, 'A color palette generator that checks WCAG contrast as you go',
      'Built a small tool: pick a base hue, it generates 10 steps in OKLCH and shows the contrast ratio of every text/background pair, with AA/AAA badges. No dependencies, 300 lines.' + #10#10 +
      'The trick was doing the lightness steps in OKLCH instead of HSL: the perceived brightness is far more even.',
      ['css', 'accessibility'], LynNull);
    SetLength(T14Ids, 3);
    T14Ids[0] := R.GetInt('postId');
    T14Ids[1] := AddSeedReply(R.GetInt('threadId'), StartTs, 3, 'mira', 'Bookmarked. Does it handle the APCA draft as well, or only WCAG 2 ratios?');
    T14Ids[2] := AddSeedReply(R.GetInt('threadId'), StartTs, 5, 'kenji', 'Only WCAG 2 for now, APCA is next on the list.', T14Ids[1]);
    FinalizeThread(R.GetInt('threadId'), T14Ids, [7, 3, 2], 112, False, False, -1, '');

    // Thread 15: First code review (solved)
    StartTs := NowTs - 25 * 86400;
    R := StartSeedThread('careers', 'sam', 25, 'First code review at a new job was brutal. Normal?',
      'My first PR got 47 comments. Most were small (naming, formatting) but a few were "why would you do it this way?". I''m feeling pretty discouraged. Is this normal?',
      ['career'], LynNull);
    SetLength(T15Ids, 3);
    T15Ids[0] := R.GetInt('postId');
    T15Ids[1] := AddSeedReply(R.GetInt('threadId'), StartTs, 2, 'zoe', '47 is a lot, but on a first PR it''s often the team dumping their unwritten conventions on you all at once. It gets better fast.');
    T15Ids[2] := AddSeedReply(R.GetInt('threadId'), StartTs, 4, 'tomas',
      'Some of it is normal, some isn''t.' + #10#10 +
      '**Normal:** lots of comments on a first PR, nitpicks about conventions nobody wrote down.' + #10#10 +
      '**Not normal:** "why would you do it this way?" with no suggestion. A good review comment says what to change and why.' + #10#10 +
      'What helped me: ask the reviewer for 20 minutes to walk through it together. You learn the conventions in one go and they see you as a person, not a diff. And suggest the team adopts a formatter, so humans stop commenting on formatting at all.');
    FinalizeThread(R.GetInt('threadId'), T15Ids, [5, 4, 8], 165, False, False, 2, 'sam');

    // Flagged spam thread waiting for moderators
    SpamRes := StartSeedThread('off-topic', 'dealsdaily', 0.2, 'Best deals on premium hosting, limited time only!!!',
      'Get **90% off** premium hosting today. Visit our site for the crypto giveaway, free followers and more. Don''t miss out, offer ends soon.',
      [], LynNull);
    SpamPostId := SpamRes.GetInt('postId');
    DbExec('INSERT INTO reports (post_id, reporter_id, reason, detail, created_at) VALUES (?, ?, ''spam'', ?, ?)',
      [LynInt(SpamPostId), LynInt(U.GetInt('priya')), LynStr('Account created today, only post is an ad.'), LynInt(NowTs - 4 * 3600)]);
    DbExec('INSERT INTO reports (post_id, reporter_id, reason, detail, created_at) VALUES (?, ?, ''spam'', '''', ?)',
      [LynInt(SpamPostId), LynInt(U.GetInt('kenji')), LynInt(NowTs - 3 * 3600)]);
    DbExec('INSERT INTO reports (post_id, reporter_id, reason, detail, created_at) VALUES (?, NULL, ''spam'', ''Automatic: contains the watched word "crypto giveaway"'', ?)',
      [LynInt(SpamPostId), LynInt(NowTs - 5 * 3600)]);
    DbExec('UPDATE posts SET hidden_reason = ''Hidden after community flags (Spam or advertising)'' WHERE id = ?', [LynInt(SpamPostId)]);
    IndexPost(SpamPostId);

    // Second open flag on rude reply in Poll thread
    DbExec('INSERT INTO reports (post_id, reporter_id, reason, detail, created_at) VALUES (?, ?, ''rude'', ''The last sentence is a bit much, maybe have a look.'', ?)',
      [LynInt(T5Ids[4]), LynInt(U.GetInt('zoe')), LynInt(NowTs - 26 * 3600)]);

    // Dismissed historical flag + mod log
    DbExec('INSERT INTO reports (post_id, reporter_id, reason, detail, status, resolved_by, resolved_at, resolution, created_at) VALUES (?, ?, ''off-topic'', '''', ''dismissed'', ?, ?, ''Dismissed: post restored — On topic for the thread'', ?)',
      [LynInt(T1Ids[2]), LynInt(U.GetInt('sam')), LynInt(U.GetInt('mira')), LynInt(NowTs - 9 * 86400), LynInt(NowTs - 10 * 86400)]);
    ModLog(U.GetInt('mira'), 'flags_dismiss', 'post', T1Ids[2], 'On topic for the thread', NowTs - 9 * 86400);

    // Seed a bookmark for Ada & Mira
    DbExec('INSERT OR IGNORE INTO bookmarks (user_id, post_id, note, created_at) VALUES (?, ?, ?, ?)',
      [LynInt(U.GetInt('mira')), LynInt(T14Ids[0]), LynStr('OKLCH contrast tool'), LynInt(NowTs - 17 * 86400)]);
    DbExec('INSERT OR IGNORE INTO bookmarks (user_id, post_id, note, created_at) VALUES (?, ?, ?, ?)',
      [LynInt(U.GetInt('ada')), LynInt(T1Ids[4]), LynStr('SQLite partial index trick'), LynInt(NowTs - 5 * 86400)]);

    // Seed private message conversations
    Cid := StartConversation(UserById(U.GetInt('tomas')), 'sam', 'Your queue question — want to pair on it?',
      'Hey Sam, saw your thread about the job queue. Happy to do a 30-minute call this week if it helps. I''ve made every mistake in that area at least twice :sweat_smile:',
      NowTs - 3 * 86400);
    AddMessage(UserById(U.GetInt('sam')), Cid, 'That would be amazing, thank you! Thursday after 17:00 CET works for me.', NowTs - 3 * 86400 + 5400);
    AddMessage(UserById(U.GetInt('tomas')), Cid, 'Thursday 17:30 it is. Bring the `EXPLAIN QUERY PLAN` output for the polling query.', NowTs - 2 * 86400);

    Cid2 := StartConversation(UserById(U.GetInt('mira')), 'ada, noor', 'Moderation rota for December',
      'Proposal:' + #10#10 + '| Week | Primary | Backup |' + #10 + '| --- | --- | --- |' + #10 + '| 49 | Mira | Noor |' + #10 + '| 50 | Ada | Mira |' + #10 + '| 51 | Noor | Ada |' + #10#10 + 'Objections?',
      NowTs - 4 * 86400);
    AddMessage(UserById(U.GetInt('ada')), Cid2, 'Works for me. @noor ok with week 51 even though it''s the holidays?', NowTs - 4 * 86400 + 7200);
    AddMessage(UserById(U.GetInt('noor')), Cid2, 'Yep, I''ll be home anyway. :+1:', NowTs - 86400);

    // Settle trust levels, badges, online presence, and older notifications
    for K := 0 to 9 do
    begin
      SettleUser(AllIds[K]);
      if K < 8 then
        DbExec('UPDATE users SET last_seen_at = ? WHERE id = ?', [LynInt(NowTs - Int64(K) * 120), LynInt(AllIds[K])])
      else
        DbExec('UPDATE users SET last_seen_at = ? WHERE id = ?', [LynInt(NowTs - 5 * 3600), LynInt(AllIds[K])]);
    end;
    DbExec('UPDATE notifications SET read_at = created_at + 3600 WHERE created_at < ?', [LynInt(NowTs - 2 * 86400)]);

    LynDbInstance.CommitTx;
  except
    LynDbInstance.RollbackTx;
    raise;
  end;
end;

procedure BootstrapInit;
begin
  RegisterPermissions;
  EnsureSchema;
  if DbScalar('SELECT COUNT(*) FROM users').AsInt(0) = 0 then
    SeedForum;
end;

end.
