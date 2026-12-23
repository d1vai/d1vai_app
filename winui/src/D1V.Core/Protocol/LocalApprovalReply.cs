using System.Text.Json;
using D1V.Core.Json;

namespace D1V.Core.Protocol;

/// <summary>What <c>approvals.respond</c> did. A daemon that predates the status answers <c>{}</c>: answered.</summary>
public enum LocalApprovalReply { Answered, AlreadyAnswered, Expired, Unknown }

public sealed record LocalApprovalsRespondResult(LocalApprovalReply Status) : IWire<LocalApprovalsRespondResult>
{
    public static LocalApprovalsRespondResult Read(JsonElement e) => new(
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty("status", out var status) && status.ValueKind == JsonValueKind.String
            ? status.GetString() switch
            {
                "answered" => LocalApprovalReply.Answered,
                "already_answered" => LocalApprovalReply.AlreadyAnswered,
                "expired" => LocalApprovalReply.Expired,
                _ => LocalApprovalReply.Unknown,
            }
            : LocalApprovalReply.Answered);

    public void Write(Utf8JsonWriter w)
    {
        w.WriteStartObject();
        w.WriteString("status", Status switch
        {
            LocalApprovalReply.AlreadyAnswered => "already_answered",
            LocalApprovalReply.Expired => "expired",
            LocalApprovalReply.Unknown => "unknown",
            _ => "answered",
        });
        w.WriteEndObject();
    }
}
