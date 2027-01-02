// Compares what Nido's .NET bindings declare with what .NET really has, for the test
// `bindings_match_dotnet`. People who use Nido never run it.
//
//	dotnet run check_bindings.cs -- declarations.txt
//
// Each line of the file is one declaration, its parts separated by tabs:
//
//	class    <assembly>  <type>
//	enum     <assembly>  <type>  <number type>  <name>=<number> …
//	constant <assembly>  <type>  <name>  <value>
//	static   <assembly>  <type>  <name>  <result>  <parameter> …
//	method   <assembly>  <type>  <name>  <result>  <parameter> …
//	new      <assembly>  <type>  <name>  <result>  <parameter> …
//	property <assembly>  <type>  <name>  <its type>  static|object  readonly|assigned
//
// Types have .NET's full names, `System.Int32&` for a `&i32`. A result can be `void`,
// or `System.String?` for a string that can be missing. It prints a line for each
// declaration that doesn't match, and then how many it checked.

#:property PublishAot=false

using System.Globalization;
using System.Reflection;

Console.Out.NewLine = "\n"; // on Windows too
var checkedCount = 0;
foreach (var line in File.ReadLines(args[0]))
{
	var parts = line.Split('\t');
	checkedCount++;
	if (Problem(parts) is { } problem)
		Console.WriteLine($"{string.Join('.', parts.Skip(2).Take(parts[0] is "class" or "enum" ? 1 : 2))}: {problem}");
}
Console.WriteLine($"checked {checkedCount}");

static string? Problem(string[] parts)
{
	Type? type;
	try { type = Assembly.Load(parts[1]).GetType(parts[2]); }
	catch (FileNotFoundException) { return $"there is no assembly {parts[1]}"; }
	if (type is not { IsPublic: true })
		return $"there is no such type in {parts[1]}";
	const BindingFlags Static = BindingFlags.Public | BindingFlags.Static;
	switch (parts[0])
	{
		case "class":
			return type.IsClass ? null : "it isn't a class";

		case "enum":
		{
			if (!type.IsEnum)
				return "it isn't an enum";
			var number = Enum.GetUnderlyingType(type).FullName;
			if (number != parts[3])
				return $"its number type is {number}, not {parts[3]}";
			var real = type.GetFields(Static).Select(f => $"{f.Name}={Convert.ToString(f.GetRawConstantValue(), CultureInfo.InvariantCulture)}").ToHashSet();
			var wrong = parts.Skip(4).Where(v => !real.Remove(v)).ToList();
			if (wrong.Count > 0)
				return $"it has no {string.Join(", ", wrong)}";
			return real.Count == 0 ? null : $"it also has {string.Join(", ", real)}";
		}

		case "constant":
		{
			if (type.GetField(parts[3], Static) is not { } field)
				return "there is no such constant";
			if (!field.IsLiteral && !field.IsInitOnly)
				return "its value can change";
			var value = field.GetValue(null);
			var same = value switch
			{
				double d => d == double.Parse(parts[4], CultureInfo.InvariantCulture),
				float f => f == float.Parse(parts[4], CultureInfo.InvariantCulture),
				_ => Convert.ToString(value, CultureInfo.InvariantCulture) == parts[4],
			};
			return same ? null : string.Create(CultureInfo.InvariantCulture, $"it is {value}, not {parts[4]}");
		}

		case "property":
		{
			var isStatic = parts[5] == "static";
			if (type.GetProperty(parts[3], isStatic ? Static : BindingFlags.Public | BindingFlags.Instance) is not { } property)
				return $"there is no such {(isStatic ? "static " : "")}property";
			if (property.PropertyType.FullName != parts[4])
				return $"its type is {property.PropertyType.FullName}, not {parts[4]}";
			if (property.GetGetMethod() == null)
				return "it can't be read";
			// An `init` property can be set only while its object is made.
			var canSet = property.GetSetMethod() is { } setter && setter.ReturnParameter.GetRequiredCustomModifiers().Length == 0;
			if (canSet != (parts[6] != "readonly"))
				return canSet ? "it isn't read-only" : "it is read-only";
			return null;
		}

		case "new":
		{
			if (type.IsAbstract)
				return "an abstract class can't be made";
			var wanted = parts.Skip(5).ToList();
			var found = type.GetConstructors().Any(m => m.GetParameters().Select(p => p.ParameterType.FullName).SequenceEqual(wanted));
			return found ? null : $"no constructor takes ({string.Join(", ", wanted)})";
		}

		case "static":
		case "method":
		{
			var named = type.GetMethods(parts[0] == "static" ? Static : BindingFlags.Public | BindingFlags.Instance).Where(m => m.Name == parts[3]).ToList();
			if (named.Count == 0)
				return $"there is no such {(parts[0] == "static" ? "static " : "")}method";
			var wanted = parts.Skip(5).ToList();
			var method = named.Find(m => m.GetParameters().Select(p => p.ParameterType.FullName).SequenceEqual(wanted));
			if (method == null)
				return $"it can't take ({string.Join(", ", wanted)})";
			var result = method.ReturnType == typeof(void) ? "void" : method.ReturnType.FullName;
			if (method.ReturnType == typeof(string) && new NullabilityInfoContext().Create(method.ReturnParameter).ReadState == NullabilityState.Nullable)
				result += "?";
			return result == parts[4] ? null : $"its result is {result}, not {parts[4]}";
		}
	}
	return $"unknown kind {parts[0]}";
}
