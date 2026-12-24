from pathlib import Path
import json
import re

root = Path(__file__).resolve().parents[1]
sources = root / "Sources" / "ShipItKit"
actions = sources / "Actions"
contracts = {}
shared = (actions / "AndroidCLIActionSupport.swift").read_text()
for path in sorted(actions.glob("*.swift")):
    source = path.read_text()
    match = re.search(r'public static let name = "([^"]+)"', source)
    if not match:
        continue
    name = match[1]
    android = "AndroidCLIFamilyAction" in source
    body = shared if android else source
    indent = "" if android else "    "
    marker = "public struct AndroidCLIWorkflowResult:" if android else "public struct Result:"
    result = body.split(marker, 1)[1].split("\n" + indent + "}", 1)[0]
    aliases = dict(re.findall(r'case (\w+) = "([^"]+)"', result))
    fields = {}
    for key, value, computed in re.findall(r'^' + indent + r'    public (?:let|var) (\w+): ([^\n{]+)(\{?)', result, re.M):
        if computed and 'func encode(' not in result:
            continue
        fields[aliases.get(key, key)] = value.strip()
    if not fields:
        raise ValueError(name)
    contracts[name] = fields

output = ["public enum ActionOutputs {", "    public static let fields: [String: [String: String]] = ["]
docs = ["# Workflow result fields", "", "Use the exact encoded field name in a step reference. A trailing question mark marks an optional result. Arrays use brackets.", "", "| Action | Result fields |", "| --- | --- |"]
for name, fields in sorted(contracts.items()):
    output.append(f'        "{name}": [')
    for key, value in fields.items():
        output.append(f'            {json.dumps(key)}: {json.dumps(value)},')
    output.append("        ],")
    docs.append(f'| `{name}` | ' + ", ".join(f'`{key}` ({value})' for key, value in fields.items()) + " |")
output.extend(["    ]", "}"])
(sources / "Introspection" / "ActionOutputs.swift").write_text("\n".join(output) + "\n")
(root / "docs" / "action-results.md").write_text("\n".join(docs) + "\n")
