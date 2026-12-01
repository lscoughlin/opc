{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: tls_test_files
notes:
  - this writes a temporary self-signed certificate with the openssl command
  - the repository holds no private key
---
}
unit Tls.TestFiles;
{$mode delphi}{$H+}
interface
{ The certificate file can also serve as the client trust anchor. }
procedure WriteTestIdentity(const ACertificateFile, AKeyFile: string);
implementation
uses SysUtils, Process;
procedure WriteTestIdentity(const ACertificateFile, AKeyFile: string);
var Output: string;
begin
  if not RunCommand('openssl', ['req', '-x509', '-newkey', 'rsa:2048', '-nodes',
    '-days', '1', '-subj', '/CN=opc-test', '-keyout', AKeyFile,
    '-out', ACertificateFile], Output, [poStderrToOutPut]) then
    raise Exception.Create('openssl could not write the test identity: ' + Output);
end;
end.
