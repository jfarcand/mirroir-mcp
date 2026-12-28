/*
 * Copyright 2026 Async-IO.org
 *
 * Licensed under the Apache License, Version 2.0 (the "License"); you may not
 * use this file except in compliance with the License. You may obtain a copy of
 * the License at
 *
 * http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS, WITHOUT
 * WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied. See the
 * License for the specific language governing permissions and limitations under
 * the License.
 */
// ABOUTME: Registers skill-related MCP tools: list_skills, get_skill.
// ABOUTME: Handles YAML and SKILL.md skill discovery, header parsing, and environment variable substitution.

import Foundation
import HelperLib

extension MirroirMCP {
    /// Register list_skills and get_skill. get_skill marks the skill's start screen
    /// on the caller's session of `sessions`, which save_compiled fingerprints the compiled file with.
    static func registerSkillTools(
        server: MCPServer, registry: TargetRegistry, sessions: PerCaller<CompilationSession>
    ) {
        // list_skills — discover available skills from config directories
        server.registerTool(MCPToolDefinition(
            name: "list_skills",
            description: """
                List all available test skills from both project-local and global \
                config directories. Returns skill names and descriptions extracted \
                from SKILL.md skills in <cwd>/.mirroir-mcp/skills/ and \
                ~/.mirroir-mcp/skills/. Only skills are listed: other Markdown \
                (READMEs, APP.md, patterns) is left out. Project-local skills with the \
                same filename override global ones.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([:]),
            ],
            handler: { _ in
                let skills = SkillLibrary.discoverSkills()
                if skills.isEmpty {
                    return .text(
                        "No skills found.\n" +
                        "Place SKILL.md files in <cwd>/.mirroir-mcp/skills/ or " +
                        "~/.mirroir-mcp/skills/")
                }

                var lines: [String] = []
                for skill in skills {
                    let desc = skill.description.isEmpty
                        ? "(no description)"
                        : skill.description
                    lines.append("- \(skill.name): \(desc)  [\(skill.source)]")
                }
                return .text(lines.joined(separator: "\n"))
            }
        ))

        // get_skill — read a skill file with environment variable substitution
        server.registerTool(MCPToolDefinition(
            name: "get_skill",
            description: """
                Read a SKILL.md by name and return its contents with \
                ${VAR} placeholders resolved from environment variables (over \
                `mirroir-mcp serve`, only from the defaults the skill writes). Looks in \
                project-local directory first, then global. The AI follows the \
                `## Steps` prose using existing MCP tools; the `## Replay` block \
                holds the same steps for `mirroir test`.
                """,
            inputSchema: [
                "type": .string("object"),
                "properties": .object([
                    "name": .object([
                        "type": .string("string"),
                        "description": .string(
                            "Skill name or path (e.g. 'login-flow' or 'slack/send-message')"),
                    ])
                ]),
                "required": .array([.string("name")]),
            ],
            handler: { args in
                guard let name = args["name"]?.asString() else {
                    return .error("Missing required parameter: name (string)")
                }

                let dirs = PermissionPolicy.skillDirs
                let (resolvedPath, ambiguous) = SkillLibrary.resolveSkill(name: name, dirs: dirs)

                if let path = resolvedPath {
                    do {
                        var content = try String(contentsOfFile: path, encoding: .utf8)
                        // A remote caller never reads this Mac's environment through a skill.
                        content = EnvPlaceholders.substitute(
                            in: content, env: server.transport == .stdio ? ProcessInfo.processInfo.environment : [:])

                        // Read before the AI runs step 1: the screen this skill starts from.
                        markSkillStart(skillPath: path, content: content,
                                       session: sessions.current, target: registry.activeTarget)

                        // Append compilation status for AI decision-making
                        let status = SkillLibrary.compilationStatus(for: path)
                        content += "\n\n\(status)"

                        return .text(content)
                    } catch {
                        return .error(
                            "Failed to read skill at \(path): \(error.localizedDescription)")
                    }
                }

                if !ambiguous.isEmpty {
                    let matches = ambiguous.map { "  - \($0)" }.joined(separator: "\n")
                    return .error(
                        "Ambiguous skill name '\(name)'. Multiple matches found:\n\(matches)\n" +
                        "Use the full path (e.g. 'apps/slack/\(name)') to disambiguate.")
                }

                // Not found — show available skills to help the user
                let skills = SkillLibrary.discoverSkills()
                if skills.isEmpty {
                    let searchedDirs = dirs.joined(separator: ", ")
                    return .error(
                        "Skill '\(name)' not found. No skills installed.\n" +
                        "Searched: \(searchedDirs)\n" +
                        "Install skills: https://github.com/jfarcand/mirroir-skills")
                }

                let available = skills.map { "  - \($0.name)" }.joined(separator: "\n")
                return .error(
                    "Skill '\(name)' not found. Available skills:\n\(available)")
            }
        ))
    }
}
