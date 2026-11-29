using Exam.Domain.Scoring;

namespace Exam.Domain.Importing;

/// <summary>
/// 科目与题组满分的取值规则：无变量的有限十进制常量。
/// 依据 requirements.md「题组与科目满分逐题求和」——需求中只有「每小题…分」使用变量，满分本身始终是常量。
/// 与 schemas/exam-manifest.schema.json 的 scoreConstant 正则等价，等价性由单元测试核对。
/// </summary>
public static class ScoreConstantRules
{
    public const int MaxLength = 32;

    public static bool IsValid(string? value) => TryParse(value, out _);

    public static bool TryParse(string? value, out ExactRational exact)
    {
        exact = ExactRational.Zero;
        return value is { Length: <= MaxLength } && ExactRational.TryParseFiniteDecimal(value, out exact);
    }
}
