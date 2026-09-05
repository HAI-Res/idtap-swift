// addTrajToSelectedGroup (TranscriptionLayer.vue:3924) → Group.addTraj (group.ts:103), plus
// group creation with the same adjacency rule (group.ts constructor).

import Foundation

public extension Group {
    /// group.ts `testForAdjacency`: members are contiguous by `num`.
    var isAdjacent: Bool {
        let nums = trajectoryNums.sorted()
        guard nums.count >= 2 else { return nums.count == trajectoryUniqueIds.count }
        return zip(nums, nums.dropFirst()).allSatisfy { $1 == $0 + 1 }
    }
}

public extension Piece {

    /// Adds the trajectory to the group `groupId` of its phrase (both on the main string, as the
    /// web's groups are), keeping members sorted by `num`. Refuses when the result would not be
    /// contiguous, leaving everything unchanged.
    mutating func addTrajectory(at loc: TrajectoryLocation, toGroup groupId: String) throws {
        let traj = try requireTrajectory(at: loc)
        let phrase = phraseGrid[loc.track][loc.phraseIdx]
        guard let gIdx = phrase.groupsGrid.indices.contains(loc.stringIdx)
                ? phrase.groupsGrid[loc.stringIdx].firstIndex(where: { $0.id == groupId }) : nil else {
            throw EditError.noSuchGroup(groupId)
        }
        var group = phrase.groupsGrid[loc.stringIdx][gIdx]
        guard !group.trajectoryUniqueIds.contains(traj.uniqueId) else { return }
        let pairs = (zip(group.trajectoryNums, group.trajectoryUniqueIds).map { ($0, $1) } + [(loc.trajIdx, traj.uniqueId)])
            .sorted { $0.0 < $1.0 }
        group.trajectoryNums = pairs.map(\.0)
        group.trajectoryUniqueIds = pairs.map(\.1)
        guard group.isAdjacent else { throw EditError.notAdjacent }
        phraseGrid[loc.track][loc.phraseIdx].groupsGrid[loc.stringIdx][gIdx] = group
        phraseGrid[loc.track][loc.phraseIdx].trajectoryGrid[loc.stringIdx][loc.trajIdx].groupId = group.id
    }

    /// Groups two or more adjacent trajectories of one phrase and string (group.ts constructor).
    /// Returns the new group's id.
    @discardableResult
    mutating func createGroup(track: Int, phraseIdx: Int, stringIdx: Int = 0, trajIdxs: [Int]) throws -> String {
        guard phraseGrid.indices.contains(track), phraseGrid[track].indices.contains(phraseIdx) else {
            throw EditError.noSuchPhrase(track: track, phraseIdx: phraseIdx)
        }
        let sorted = trajIdxs.sorted()
        guard sorted.count >= 2 else { throw EditError.notEditable("Group must have at least 2 trajectories") }
        for i in sorted {
            _ = try requireTrajectory(at: TrajectoryLocation(track: track, phraseIdx: phraseIdx, stringIdx: stringIdx, trajIdx: i))
        }
        let ids = sorted.map { phraseGrid[track][phraseIdx].trajectoryGrid[stringIdx][$0].uniqueId }
        let group = Group(trajectoryUniqueIds: ids, trajectoryNums: sorted)
        guard group.isAdjacent else { throw EditError.notAdjacent }
        while phraseGrid[track][phraseIdx].groupsGrid.count <= stringIdx { phraseGrid[track][phraseIdx].groupsGrid.append([]) }
        phraseGrid[track][phraseIdx].groupsGrid[stringIdx].append(group)
        for i in sorted { phraseGrid[track][phraseIdx].trajectoryGrid[stringIdx][i].groupId = group.id }
        return group.id
    }
}
