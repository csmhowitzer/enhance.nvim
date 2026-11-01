using System.Runtime.InteropServices;
using System.Text;
using Enhance.Helper;

Console.InputEncoding = new UTF8Encoding(false);
Console.OutputEncoding = new UTF8Encoding(false);
using var cancellation = new CancellationTokenSource();
// enhance.nvim cancels with SIGINT (and older versions or other tools may send SIGTERM): cancelling the
// token makes the driver stop the query on the server (SQL Server attention, MySQL KILL QUERY), then the
// helper still writes its response and exits
Console.CancelKeyPress += (_, eventArgs) => {
    eventArgs.Cancel = true;
    cancellation.Cancel();
};
using var terminate = PosixSignalRegistration.Create(PosixSignal.SIGTERM, context => {
    context.Cancel = true;
    cancellation.Cancel();
});
return await HelperHost.RunAsync(Console.In, Console.Out, args, new DriverExecutor(), cancellation.Token);
