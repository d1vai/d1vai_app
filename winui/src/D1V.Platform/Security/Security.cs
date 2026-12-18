using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using Windows.Security.Credentials.UI;

namespace D1V.Platform.Security;

public enum ConsentResult { Verified, Canceled, Unavailable, Failed }

/// <summary>
/// Asks the user to prove presence before a dangerous choice (the Bypass Permissions preset), as
/// the Mac's DeviceOwnerAuthenticator does with Touch ID. Windows Hello when set up; otherwise the
/// app shows its own confirmation dialog.
/// </summary>
public interface IUserConsentService
{
    Task<bool> IsAvailableAsync();
    Task<ConsentResult> RequestAsync(IntPtr window, string message);
}

/// <summary>Windows Hello through UserConsentVerifier, parented to the app window (IUserConsentVerifierInterop).</summary>
public sealed class WindowsHelloConsentService : IUserConsentService
{
    public async Task<bool> IsAvailableAsync()
    {
        try { return await UserConsentVerifier.CheckAvailabilityAsync() == UserConsentVerifierAvailability.Available; }
        catch (Exception) { return false; }
    }

    public async Task<ConsentResult> RequestAsync(IntPtr window, string message)
    {
        if (!await IsAvailableAsync()) return ConsentResult.Unavailable;
        try
        {
            var result = window == IntPtr.Zero
                ? await UserConsentVerifier.RequestVerificationAsync(message)
                : await RequestForWindowAsync(window, message);
            return result switch
            {
                UserConsentVerificationResult.Verified => ConsentResult.Verified,
                UserConsentVerificationResult.Canceled => ConsentResult.Canceled,
                UserConsentVerificationResult.DeviceNotPresent or UserConsentVerificationResult.NotConfiguredForUser
                    or UserConsentVerificationResult.DisabledByPolicy => ConsentResult.Unavailable,
                _ => ConsentResult.Failed,
            };
        }
        catch (Exception)
        {
            return ConsentResult.Failed;
        }
    }

    private static unsafe Windows.Foundation.IAsyncOperation<UserConsentVerificationResult> RequestForWindowAsync(IntPtr window, string message)
    {
        // Desktop apps have no CoreWindow: IUserConsentVerifierInterop on the activation factory takes an HWND.
        const string className = "Windows.Security.Credentials.UI.UserConsentVerifier";
        var interopIid = new Guid("39E050C3-4E74-441A-8DC0-B81104DF949C");
        Marshal.ThrowExceptionForHR(WindowsCreateString(className, className.Length, out var classId));
        IntPtr factory;
        try { Marshal.ThrowExceptionForHR(RoGetActivationFactory(classId, ref interopIid, out factory)); }
        finally { WindowsDeleteString(classId); }
        Marshal.ThrowExceptionForHR(WindowsCreateString(message, message.Length, out var text));
        try
        {
            var iid = WinRT.GuidGenerator.CreateIID(typeof(Windows.Foundation.IAsyncOperation<UserConsentVerificationResult>));
            // IInspectable has six slots (IUnknown 3 + IInspectable 3); the method is the seventh.
            var vtable = *(IntPtr**)factory;
            var method = (delegate* unmanaged[Stdcall]<IntPtr, IntPtr, IntPtr, Guid*, IntPtr*, int>)vtable[6];
            IntPtr operation;
            Marshal.ThrowExceptionForHR(method(factory, window, text, &iid, &operation));
            try { return WinRT.MarshalInterface<Windows.Foundation.IAsyncOperation<UserConsentVerificationResult>>.FromAbi(operation); }
            finally { Marshal.Release(operation); }
        }
        finally
        {
            WindowsDeleteString(text);
            Marshal.Release(factory);
        }
    }

    [DllImport("combase.dll", CharSet = CharSet.Unicode)]
    private static extern int WindowsCreateString(string source, int length, out IntPtr hstring);
    [DllImport("combase.dll")]
    private static extern int WindowsDeleteString(IntPtr hstring);
    [DllImport("combase.dll")]
    private static extern int RoGetActivationFactory(IntPtr classId, ref Guid iid, out IntPtr factory);
}

/// <summary>
/// Somewhere to keep the few secrets the app itself must hold (none yet: the Mac app deliberately
/// never stores the model provider's API key, and neither does this one — the daemon owns it).
/// </summary>
public interface ISecretStore
{
    void Set(string name, string secret);
    string? Get(string name);
    void Delete(string name);
}

/// <summary>DPAPI (CurrentUser) files under <c>%LOCALAPPDATA%\D1V\secrets</c>: readable only by this Windows user.</summary>
public sealed class DpapiSecretStore : ISecretStore
{
    private static readonly byte[] Entropy = Encoding.UTF8.GetBytes("ai.d1v.windows.secret.v1");
    private readonly string _directory;

    public DpapiSecretStore(string directory) => _directory = directory;

    /// <summary>Names that look like a model provider key are refused, to keep the Mac's rule.</summary>
    public static bool IsForbiddenName(string name) =>
        name.Contains("provider", StringComparison.OrdinalIgnoreCase) || name.Contains("api_key", StringComparison.OrdinalIgnoreCase)
        || name.Contains("apikey", StringComparison.OrdinalIgnoreCase);

    public void Set(string name, string secret)
    {
        if (IsForbiddenName(name)) throw new InvalidOperationException("The app never stores model provider keys.");
        Directory.CreateDirectory(_directory);
        var data = ProtectedData.Protect(Encoding.UTF8.GetBytes(secret), Entropy, DataProtectionScope.CurrentUser);
        File.WriteAllBytes(PathFor(name), data);
    }

    public string? Get(string name)
    {
        var path = PathFor(name);
        if (!File.Exists(path)) return null;
        try { return Encoding.UTF8.GetString(ProtectedData.Unprotect(File.ReadAllBytes(path), Entropy, DataProtectionScope.CurrentUser)); }
        catch (CryptographicException) { return null; }
    }

    public void Delete(string name)
    {
        var path = PathFor(name);
        if (File.Exists(path)) File.Delete(path);
    }

    private string PathFor(string name)
    {
        var safe = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(name)))[..32];
        return Path.Combine(_directory, safe + ".bin");
    }
}
