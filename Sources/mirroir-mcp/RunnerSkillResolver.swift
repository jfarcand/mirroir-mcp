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
// ABOUTME: Resolves a skill name for the CLI runners (`mirroir test`, `mirroir compile`) to the file they can replay.
// ABOUTME: Weighs the same copies as MCP resolution, then says which runs, which cannot, or that the name is ambiguous.

import Foundation

/// What a skill name resolves to for the CLI runners.
enum RunnerSkillResolution: Equatable {
    /// The file to run.
    case run(String)
    /// The file the name means, which cannot run; loading it reports why.
    case unusable(String)
    /// Several different skills share the name.
    case ambiguous([String])
    /// No skill has this name.
    case notFound
}

/// Resolves skill names for the CLI runners over the copies MCP resolution weighs
/// (`SkillLibrary.exactSkillCopies`, `SkillLibrary.basenameSkillGroups`).
///
/// For each skill the runner takes the copy MCP resolution picks, the file `get_skill`
/// and `save_compiled` use for that name, when `accept` takes it. A skill whose copies
/// all have nothing to replay from (`SkillFileLoader.hasNoReplaySource`) is not a CLI
/// skill and neither runs nor hides another of its name. Any other skill that cannot
/// run is reported, never swapped for a different copy or a different skill that
/// shares its basename, whose result would be reported as this one's.
enum RunnerSkillResolver {

    static func resolve(
        name: String,
        dirs: [String],
        accept: (String) -> Bool = SkillFileLoader.isReplayable
    ) -> RunnerSkillResolution {
        let exact = SkillLibrary.exactSkillCopies(name: name, dirs: dirs)
        if let first = exact.first, accept(first) {
            return .run(first)
        }
        // The file reported is the one MCP resolution picks, never a farther copy.
        if let first = exact.first, !exact.allSatisfy(SkillFileLoader.hasNoReplaySource) {
            return .unusable(first)
        }

        var runnable: [String] = []
        var blocked: [String] = []
        var counted: [String] = []
        var neverCompiled: [String] = []
        for group in SkillLibrary.basenameSkillGroups(name: name, dirs: dirs, sameExtensionOnly: true) {
            if let first = group.paths.first, accept(first) {
                runnable.append(first)
            } else if let first = group.paths.first,
                      !group.paths.allSatisfy(SkillFileLoader.hasNoReplaySource) {
                blocked.append(first)
            } else {
                neverCompiled.append(contentsOf: group.paths)
                continue
            }
            counted.append(group.relPath)
        }

        if counted.count > 1 {
            return .ambiguous(counted)
        }
        if let path = runnable.first {
            return .run(path)
        }
        if let path = blocked.first ?? exact.first ?? neverCompiled.first {
            return .unusable(path)
        }
        return .notFound
    }
}
