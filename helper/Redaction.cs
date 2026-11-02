namespace Enhance.Helper;

public static class Redaction
{
    // Shorter passwords would match ordinary words ("p" inside every message); drivers don't echo the
    // password, so this only guards against a rare leak, never at the cost of unreadable messages
    public const int MinimumLength = 6;

    public static string Apply(string text, string? password) =>
        string.IsNullOrEmpty(password) || password.Length < MinimumLength
            ? text : text.Replace(password, "[redacted]", StringComparison.Ordinal);
}
