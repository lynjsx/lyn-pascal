# Cache

```pascal
// ui/pages/Index.lynpa
function slow_answer: TLynVal;
begin
  Result := LynCacheGet('answer');
  if not Result.IsNull then Exit;
  Result := LynObj(['made_at', DateTimeToUnix(Now, False), 'number', Random(1000000)]);
  LynCachePut('answer', Result, 60);
end;

// @Page('/')
function Index(props: TLynVal): TLynNode;
begin
  Result := (<main><p>{slow_answer['number']}</p></main>);
end;

// @Rpc
// @Public
procedure forget_answer;
begin
  LynCacheForget('answer');
end;
```

`LynCachePut(key, value, seconds)` keeps any value; 0 seconds means until the process ends. `LynCacheGet(key, otherwise)` gives it back, `LynCacheForget(key)` and `LynCacheClear` drop one or all. Put into the key what the answer depends on, above all whose it is: `'stats:' + LynAuthId.AsStr`.

It is in the memory of the process: at most 10,000 entries, gone after a restart, and not shared with `queue:work` or a second server. For what should last longer or be shared there are files: `LynCacheFilePut(folder, key, value, seconds)` and `LynCacheFileGet(folder, key, otherwise)`. There is no Redis or Memcached.
