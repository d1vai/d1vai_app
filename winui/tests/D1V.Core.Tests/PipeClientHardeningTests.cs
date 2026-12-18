using D1V.Core.Transport;

namespace D1V.Core.Tests;

/// <summary>The daemon pipe client: local pipes only, and the server is checked before anything is sent.</summary>
public class PipeClientHardeningTests
{
    [Theory]
    [InlineData(@"\\server\pipe\d1vd-x")]
    [InlineData(@"\\10.0.0.5\pipe\d1vd-x")]
    [InlineData(@"\\localhost\pipe\d1vd-x")]
    [InlineData(@"\\?\pipe\d1vd-x")]
    [InlineData(@"\\.\pipe\")]
    [InlineData(@"a\b")]
    [InlineData("")]
    public void RemoteOrMalformedEndpointsAreRefused(string text) => Assert.Throws<FormatException>(() => DaemonEndpoint.Parse(text));

    [Fact]
    public void LocalEndpointsParse()
    {
        Assert.Equal(new DaemonEndpoint("d1vd-x"), DaemonEndpoint.Parse(@"\\.\pipe\d1vd-x"));
        Assert.Equal(new DaemonEndpoint("d1vd-x"), DaemonEndpoint.Parse(" d1vd-x\n"));
        Assert.True(new DaemonEndpoint("d1vd-x").IsLocal);
        Assert.False(new DaemonEndpoint("d1vd-x", "server").IsLocal);
    }

    [Fact]
    public void AnEndpointFileNamingAnotherServerFallsBackToTheComputedPipe()
    {
        var env = new Dictionary<string, string> { ["LOCALAPPDATA"] = @"C:\Users\Ada\AppData\Local" };
        var resolver = new DefaultDaemonEndpointResolver(k => env.GetValueOrDefault(k), _ => @"\\evil\pipe\d1vd");
        var endpoint = resolver.Resolve()!;
        Assert.True(endpoint.IsLocal);
        Assert.StartsWith("d1vd-", endpoint.PipeName);
    }

    [Fact]
    public async Task ConnectingToARemoteEndpointFailsWithoutTouchingTheNetwork()
    {
        var error = await Assert.ThrowsAsync<LocalTransportException>(() =>
            NamedPipeTransport.ConnectAsync(new DaemonEndpoint("d1vd-x", "server"), TimeSpan.FromMilliseconds(100)));
        Assert.Equal(LocalTransportError.ConnectFailed, error.Error);
    }

    /// <summary>A pipe whose server is not the daemon is closed before a single frame is sent.</summary>
    [Fact]
    public async Task TheServerIsVerifiedBeforeAnythingIsSent()
    {
        var name = "d1v-test-" + Guid.NewGuid().ToString("N")[..12];
        await using var server = new System.IO.Pipes.NamedPipeServerStream(name, System.IO.Pipes.PipeDirection.InOut, 1,
            System.IO.Pipes.PipeTransmissionMode.Byte, System.IO.Pipes.PipeOptions.Asynchronous | System.IO.Pipes.PipeOptions.CurrentUserOnly);
        var accepted = server.WaitForConnectionAsync();
        var asked = 0;
        var previous = NamedPipeTransport.ServerVerifier;
        // Other tests may connect meanwhile: only this pipe is refused and counted.
        NamedPipeTransport.ServerVerifier = (_, endpoint) =>
        {
            if (endpoint.PipeName != name) return null;
            asked++;
            return "not d1vd.exe";
        };
        try
        {
            var error = await Assert.ThrowsAsync<LocalTransportException>(() =>
                NamedPipeTransport.ConnectAsync(new DaemonEndpoint(name), TimeSpan.FromSeconds(5)));
            Assert.Contains("not d1vd.exe", error.Message);
            Assert.Equal(1, asked);
            await accepted;
            // The client hung up without writing: the server reads end-of-stream.
            var buffer = new byte[16];
            Assert.Equal(0, await server.ReadAsync(buffer));
        }
        finally
        {
            NamedPipeTransport.ServerVerifier = previous;
        }
    }
}
