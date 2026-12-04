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
// ABOUTME: The skill files on disk: discovery under the skill directories, name resolution, exact copies
// ABOUTME: across directories, and whether a skill's compiled file is fresh. list_skills, get_skill and the CLI use it.

import Foundation
import HelperLib

/// Finds and resolves SKILL.md skills under the skill directories.
enum SkillLibrary {

    /// Metadata extracted from a skill YAML file header.
    struct SkillInfo {
        let name: String
        let description: String
        let source: String
    }

    /// Recursively scan skill directories and return metadata for each SKILL.md found.
    /// Only files that are skills count (`SkillFileClassifier`): READMEs, APP.md files
    /// and pattern data are left out. Project-local files override global files with
    /// the same relative path.
    static func discoverSkills(in dirs: [String] = PermissionPolicy.skillDirs) -> [SkillInfo] {
        var seenStems = Set<String>()
        var skills: [SkillInfo] = []

        for dir in dirs {
            let source = dir.hasPrefix(PermissionPolicy.globalConfigDir) ? "global" : "local"
            for relPath in findSkillFiles(in: dir) {
                let stem = skillStem(relPath)
                if seenStems.contains(stem) { continue }

                let filePath = dir + "/" + relPath
                guard let content = try? String(contentsOfFile: filePath, encoding: .utf8),
                      SkillFileClassifier.isSkill(content: content)
                else { continue }
                seenStems.insert(stem)
                skills.append(SkillFrontMatter.extractSkillHeader(from: filePath, source: source))
            }
        }
        return skills
    }

    /// Recursively find all skill files under a directory: a skills directory holds
    /// SKILL.md skills only. Returns relative paths sorted.
    static func findSkillFiles(in baseDir: String) -> [String] {
        findFiles(in: baseDir) { $0.hasSuffix(".md") }
    }

    /// Recursively find all .yaml files under a directory, returning relative paths sorted.
    static func findYAMLFiles(in baseDir: String) -> [String] {
        findFiles(in: baseDir) { $0.hasSuffix(".yaml") }
    }

    /// Shared file enumeration: recursively scan a directory and return relative paths
    /// matching the given predicate, sorted alphabetically.
    private static func findFiles(
        in baseDir: String,
        matching predicate: (String) -> Bool
    ) -> [String] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(atPath: baseDir) else { return [] }
        var relPaths: [String] = []
        while let entry = enumerator.nextObject() as? String {
            if predicate(entry) { relPaths.append(entry) }
        }
        return relPaths.sorted()
    }

    /// Extract the stem (path without extension) from a skill relative path.
    /// Used for deduplication when both .md and .yaml exist.
    static func skillStem(_ relPath: String) -> String {
        if relPath.hasSuffix(".yaml") {
            return String(relPath.dropLast(5))
        }
        if relPath.hasSuffix(".md") {
            return String(relPath.dropLast(3))
        }
        return relPath
    }

    /// Resolve a skill name to a SKILL.md path, supporting both exact relative paths and
    /// basename lookup.
    /// Returns (resolvedPath, ambiguousMatches). If resolvedPath is non-nil, it's the unique match.
    /// If ambiguousMatches is non-empty, multiple files matched the basename.
    /// The CLI runners resolve with `RunnerSkillResolver`, over the same copies.
    static func resolveSkill(
        name: String,
        dirs: [String]
    ) -> (path: String?, ambiguous: [String]) {
        // Phase 1: exact relative path, nearer dir first
        if let exact = exactSkillCopies(name: name, dirs: dirs).first {
            return (exact, [])
        }
        // Phase 2: basename across all directories, one match per skill path
        let groups = basenameSkillGroups(name: name, dirs: dirs, sameExtensionOnly: false)
        if groups.count > 1 {
            return (nil, groups.map(\.relPath))
        }
        return (groups.first?.paths.first, [])
    }

    /// The SKILL.md files an exact relative skill name points at, nearer directory
    /// first; the name may carry its `.md` extension. A name that leaves the skill
    /// directories (`SkillNameContainment`) points at none.
    static func exactSkillCopies(name: String, dirs: [String]) -> [String] {
        guard SkillNameContainment.staysInside(name) else { return [] }
        let candidate = name.hasSuffix(".md") ? name : name + ".md"
        return dirs.map { ($0, $0 + "/" + candidate) }
            .filter { dir, path in
                FileManager.default.fileExists(atPath: path) && SkillNameContainment.isInside(path, dir)
            }
            .map(\.1)
    }

    /// Every skill whose file name matches the basename of `name`, one entry per path
    /// under the skill dir, each with its copies nearer directory first: a project-local
    /// copy overrides a global one, as `discoverSkills` lists them. With
    /// `sameExtensionOnly`, a name given with its extension matches only files of
    /// that extension.
    static func basenameSkillGroups(
        name: String, dirs: [String], sameExtensionOnly: Bool
    ) -> [(relPath: String, paths: [String])] {
        let fileName = (name as NSString).lastPathComponent
        let hasExtension = name.hasSuffix(".yaml") || name.hasSuffix(".md")
        let targetStem = hasExtension ? (fileName as NSString).deletingPathExtension : fileName
        let wantedExtension = (name as NSString).pathExtension
        // A name with folders ("mail/read-unread") matches only skills whose path ends with them.
        let wantedPathStem: String? = name.contains("/") ? skillStem(name) : nil

        var fullStems: [String] = []
        var groups: [String: (relPath: String, paths: [String])] = [:]
        for dir in dirs {
            for relPath in findSkillFiles(in: dir) {
                guard skillStem((relPath as NSString).lastPathComponent) == targetStem else { continue }
                if let wanted = wantedPathStem, !("/" + skillStem(relPath)).hasSuffix("/" + wanted) {
                    continue
                }
                if sameExtensionOnly, hasExtension,
                   (relPath as NSString).pathExtension != wantedExtension { continue }
                let fullStem = skillStem(relPath)
                if groups[fullStem] == nil {
                    fullStems.append(fullStem)
                    groups[fullStem] = (relPath, [])
                }
                groups[fullStem]?.paths.append(dir + "/" + relPath)
            }
        }
        return fullStems.compactMap { groups[$0] }
    }

    /// Check compilation status for a skill file and return a status string.
    /// Used by get_skill to inform the AI whether compilation is needed.
    /// Only checks version and source hash — dimension staleness is deferred to the
    /// test runner which has actual window dimensions from the active target.
    static func compilationStatus(for skillPath: String) -> String {
        let loaded: CompiledSkill?
        do {
            loaded = try CompiledSkillIO.load(for: skillPath)
        } catch {
            let reason = CompiledSkillIO.unreadableStaleness(skillPath: skillPath, error: error)
            return "[Compiled: stale \u{2014} \(reason)]"
        }
        guard let compiled = loaded else {
            return "[Not compiled \u{2014} use record_step after each step to compile]"
        }

        if let reason = CompiledSkillIO.sourceStaleness(compiled: compiled, skillPath: skillPath) {
            return "[Compiled: stale \u{2014} \(reason)]"
        }

        return "[Compiled: fresh]"
    }
}
