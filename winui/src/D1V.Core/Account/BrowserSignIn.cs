using System.Security.Cryptography;
using System.Text;

namespace D1V.Core.Account;

/// <summary>
/// "Continue with D1V": the user confirms on d1v.ai in the browser, where they may already be
/// signed in, and the page hands a one-time code back through <c>d1vai://login</c> (BrowserSignIn.swift).
/// The code alone is worth nothing: it is exchanged together with <see cref="Verifier"/>, which
/// never leaves this app (PKCE), and an answer to another request (<c>state</c>) is ignored.
/// </summary>
public sealed class BrowserSignIn(string? state = null, string? verifier = null)
{
    public const string Provider = "d1v";
    public static readonly Uri Page = new("https://www.d1v.ai/login");

    public string State { get; } = state ?? Random();
    public string Verifier { get; } = verifier ?? Random();

    /// <summary>32 random bytes, 43 characters.</summary>
    public static string Random() => Base64Url(RandomNumberGenerator.GetBytes(32));

    public string Challenge => Base64Url(SHA256.HashData(Encoding.UTF8.GetBytes(Verifier)));

    /// <param name="device">Only the kind of device: its name can hold the user's own.</param>
    public Uri Url(string device = "Windows PC") => new(
        $"{Page}?app_login=1&code_challenge={Challenge}&state={Uri.EscapeDataString(State)}&device={Uri.EscapeDataString(device)}");

    /// <summary>Whether <paramref name="url"/> is the browser's answer to any request of this kind.</summary>
    public static bool IsCallback(Uri url) =>
        OAuthCallback.IsLoginCallback(url) && OAuthCallback.Query(url).GetValueOrDefault("provider") == Provider;

    /// <summary>Whether <paramref name="url"/> answers this request.</summary>
    public bool Matches(Uri url) => IsCallback(url) && CryptographicOperations.FixedTimeEquals(
        Encoding.UTF8.GetBytes(OAuthCallback.Query(url).GetValueOrDefault("state") ?? ""), Encoding.UTF8.GetBytes(State));

    private static string Base64Url(byte[] data) => Convert.ToBase64String(data).Replace('+', '-').Replace('/', '_').TrimEnd('=');

    public override string ToString() => "BrowserSignIn";
}
