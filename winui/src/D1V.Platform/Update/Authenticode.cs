using System.Runtime.InteropServices;
using System.Security.Cryptography.X509Certificates;

namespace D1V.Platform.Update;

public enum SignatureStatus { Unsigned, Valid, Invalid }

/// <summary>The Authenticode state of a file and, when signed, who signed it.</summary>
public sealed record SignatureState(SignatureStatus Status, string? Subject = null, string? Thumbprint = null, int Error = 0)
{
    public static SignatureState Unsigned { get; } = new(SignatureStatus.Unsigned);
    public bool IsValid => Status == SignatureStatus.Valid;
}

public interface ISignatureVerifier
{
    SignatureState Verify(string path, bool checkRevocation = false);
}

/// <summary>WinVerifyTrust (the check Explorer and SmartScreen make) plus the signer's certificate.</summary>
public sealed class Authenticode : ISignatureVerifier
{
    public static Authenticode Instance { get; } = new();

    SignatureState ISignatureVerifier.Verify(string path, bool checkRevocation) => Verify(path, checkRevocation);

    public static SignatureState Verify(string path, bool checkRevocation = false)
    {
        if (!OperatingSystem.IsWindows() || !File.Exists(path)) return SignatureState.Unsigned;
        var result = WinVerifyTrustFile(path, checkRevocation);
        if (result == TRUST_E_NOSIGNATURE || result == TRUST_E_SUBJECT_FORM_UNKNOWN || result == TRUST_E_PROVIDER_UNKNOWN)
            return SignatureState.Unsigned;
        string? subject = null, thumbprint = null;
        try
        {
#pragma warning disable SYSLIB0057 // no X509CertificateLoader equivalent for a signed PE file
            using var cert = new X509Certificate2(X509Certificate.CreateFromSignedFile(path));
#pragma warning restore SYSLIB0057
            subject = cert.Subject;
            thumbprint = cert.Thumbprint;
        }
        catch (Exception) { }
        return result == 0 ? new SignatureState(SignatureStatus.Valid, subject, thumbprint) : new SignatureState(SignatureStatus.Invalid, subject, thumbprint, result);
    }

    private const int TRUST_E_NOSIGNATURE = unchecked((int)0x800B0100);
    private const int TRUST_E_SUBJECT_FORM_UNKNOWN = unchecked((int)0x800B0003);
    private const int TRUST_E_PROVIDER_UNKNOWN = unchecked((int)0x800B0001);
    private static readonly Guid GenericVerifyV2 = new("00AAC56B-CD44-11d0-8CC2-00C04FC295EE");

    private static int WinVerifyTrustFile(string path, bool checkRevocation)
    {
        var fileInfo = new WINTRUST_FILE_INFO { cbStruct = (uint)Marshal.SizeOf<WINTRUST_FILE_INFO>(), pcwszFilePath = path };
        var filePtr = Marshal.AllocHGlobal(Marshal.SizeOf<WINTRUST_FILE_INFO>());
        try
        {
            Marshal.StructureToPtr(fileInfo, filePtr, false);
            var data = new WINTRUST_DATA
            {
                cbStruct = (uint)Marshal.SizeOf<WINTRUST_DATA>(),
                dwUIChoice = 2, // WTD_UI_NONE
                fdwRevocationChecks = checkRevocation ? 1u : 0u, // WTD_REVOKE_WHOLECHAIN : WTD_REVOKE_NONE
                dwUnionChoice = 1, // WTD_CHOICE_FILE
                pFile = filePtr,
                dwStateAction = 1, // WTD_STATEACTION_VERIFY
                dwProvFlags = checkRevocation ? 0u : 0x1000u, // WTD_CACHE_ONLY_URL_RETRIEVAL when not checking revocation
            };
            var action = GenericVerifyV2;
            var result = WinVerifyTrust(new IntPtr(-1), ref action, ref data);
            data.dwStateAction = 2; // WTD_STATEACTION_CLOSE
            WinVerifyTrust(new IntPtr(-1), ref action, ref data);
            return result;
        }
        finally
        {
            Marshal.DestroyStructure<WINTRUST_FILE_INFO>(filePtr);
            Marshal.FreeHGlobal(filePtr);
        }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct WINTRUST_FILE_INFO
    {
        public uint cbStruct;
        public string pcwszFilePath;
        public IntPtr hFile;
        public IntPtr pgKnownSubject;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct WINTRUST_DATA
    {
        public uint cbStruct;
        public IntPtr pPolicyCallbackData;
        public IntPtr pSIPClientData;
        public uint dwUIChoice;
        public uint fdwRevocationChecks;
        public uint dwUnionChoice;
        public IntPtr pFile;
        public uint dwStateAction;
        public IntPtr hWVTStateData;
        public IntPtr pwszURLReference;
        public uint dwProvFlags;
        public uint dwUIContext;
        public IntPtr pSignatureSettings;
    }

    [DllImport("wintrust.dll", CharSet = CharSet.Unicode)]
    private static extern int WinVerifyTrust(IntPtr hwnd, ref Guid action, ref WINTRUST_DATA data);
}
