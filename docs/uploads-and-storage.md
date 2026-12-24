# Uploads and storage

```pascal
// ui/pages/Index.lynpa
// @Page('/')
function Index(props: TLynVal): TLynNode;
var
  said: TLynVal;
begin
  said := state('');
  Result := (
    <main>
      <input type="file" id="file" />
      <button onClick={procedure begin
        let form := new FormData();
        form.append('picture', document.getElementById('file').files[0]);
        let res := await fetch('/api/pictures', { method: 'POST', body: form });
        let answer := await res.json();
        said := answer['error'] ?? answer['name'];
      end}>Send</button>
      <p>{said}</p>
    </main>
  );
end;

// @Route('POST', '/api/pictures')
// @RateLimit(10, 60)
function UploadPicture(const Req: TLynRequest): TLynResponse;
var
  why, name: AnsiString;
begin
  if Length(Req.Files) = 0 then LynThrow(422, 'Which picture?');
  if not LynValidateUpload(Req.Files[0], 2 * 1024 * 1024, ['image/png', 'image/jpeg'], why) then
    LynThrow(422, why);
  name := LynUploadName(Req.Files[0]);
  LynStoragePut('pictures/' + name, Req.Files[0].Content);
  Result := LynResJson(LynObj(['name', name]), 201);
end;

// @Route('GET', '/pictures/:name')
function ShowPicture(const Req: TLynRequest): TLynResponse;
begin
  Result := LynResFile(LynJoinPath(LynJoinPath(GLynConfig.RootDir, GLynConfig.StorageDir), 'pictures'), Req.Params.GetStr('name'));
end;
```

- `Req.Files` has `FieldName`, `FileName`, `MimeType`, `Size` and `Content` of each; the other fields are in `Req.Form`.
- What a file is, is read from its content: `MimeType` isn't what the browser said. Known are PNG, JPEG, GIF, WebP, PDF, ZIP, SVG, HTML and kinds of text.
- `LynValidateUpload` checks size and kind. Leave `image/svg+xml` and `text/html` out of the list unless you need them: they can contain scripts.
- `LynUploadName` makes a random name with the right ending. `FileName` is what the visitor wrote: show it, but don't store the file under it.

Whoever may see an upload is your decision: `ShowPicture` above shows it to everybody who has the name.

## Storage

Files that aren't served by themselves: below `"storage"` of `lyn.json` (`storage`), readable only for the user that runs the server.

`LynStoragePut(name, content)`, `LynStorageGet(name, content)` (False when there is none), `LynStorageExists`, `LynStorageDelete`, `LynStorageList(folder)`. A name that leads out of the folder, or starts with a dot, is refused.

`LynResFile` gives a file to the visitor. HTML, SVG and XML are sent as downloads that can't run anything, so that a page somebody uploaded doesn't become a page of your site; for files of your own there is `LynResFile(folder, name, True)`.

Only this folder is there. For S3 and the like Lyn Pascal can sign a request (`LynAwsSigV4Headers`), but sending it, large files in parts and temporary addresses are yours to write.

## How much is taken

A request is at most 10 MB (`LYN_MAX_BODY_BYTES`), and it is kept in memory. More is refused with a 413 before it is read.
