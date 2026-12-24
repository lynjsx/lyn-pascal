# Mail

```pascal
// ui/pages/Index.lynpa
// @Page('/')
function Index(props: TLynVal): TLynNode;
begin
  Result := (<main><h1>Invitations</h1></main>);
end;

// @Rpc
// @Auth
// @RateLimit(5, 60)
procedure invite(const email: AnsiString);
begin
  LynValidate(LynObj(['email', email]), LynObj(['email', 'required|email|max:200']));
  LynMailSend(email, 'You are invited', 'Open https://example.com/join to join.', 'team@example.com');
end;
```

`LynMailSend(to, subject, text, from)` sends a plain text to one address. Where it goes depends on the settings:

- **Without `LYN_SMTP_URL`** nothing leaves the computer. While developing, the tab **Sent Mail** of [Lyn Studio](studio.md) shows what would have been sent; in code, `LynMailSent` has it.
- **With it**, over that server: `smtps://mail.example.com:465`, or `smtp://mail.example.com:587`, where an encrypted connection is required too unless the server is this computer. `LYN_SMTP_USER` and `LYN_SMTP_PASSWORD` are the account.

The call waits for the server, so send from a [job](queue-and-schedule.md) when there are many. An error is an exception without the server's words in it; those are in the log. Line breaks in an address or a subject are taken out, so that nobody adds a header of their own.

HTML, attachments and several recipients aren't there.
