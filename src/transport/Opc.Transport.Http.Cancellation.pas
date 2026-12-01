{**
---
license: LGPL-2.1-only WITH Independent-modules-exception
copyright: Copyright 2026 Liam Seamus Coughlin
keywords: http_cancellation
notes:
  - the token combines stream state, service shutdown, and a monotonic deadline
---
}
unit Opc.Transport.Http.Cancellation;
{$mode delphi}{$H+}{$interfaces com}
interface
uses Http2.Server, Opc.Core.Cancellation;
type
  THttpCancellation = class(TInterfacedObject, IOpcCancellationToken)
  private
    FRequest: IServerRequest;
    FSse: ISseStream;
    FShutdown: IOpcCancellationToken;
    FDeadline: QWord;
  public
    constructor Create(const Request: IServerRequest; const Sse: ISseStream;
      const Shutdown: IOpcCancellationToken; Deadline: QWord);
    function IsCancelled: Boolean;
    procedure ThrowIfCancelled;
  end;
implementation
uses SysUtils, Opc.Core.Errors;
constructor THttpCancellation.Create(const Request: IServerRequest; const Sse: ISseStream;
  const Shutdown: IOpcCancellationToken; Deadline: QWord);
begin inherited Create; FRequest := Request; FSse := Sse; FShutdown := Shutdown; FDeadline := Deadline; end;
function THttpCancellation.IsCancelled: Boolean;
begin
  Result := (GetTickCount64>=FDeadline) or ((FShutdown<>nil) and FShutdown.IsCancelled) or
    ((FSse<>nil) and not FSse.IsOpen) or ((FRequest<>nil) and FRequest.IsCancelled);
end;
procedure THttpCancellation.ThrowIfCancelled;
begin
  if GetTickCount64>=FDeadline then raise EOpcServiceError.Create(secDeadlineExceeded,'Request deadline reached');
  if IsCancelled then raise EOpcCancelled.Create;
end;
end.
