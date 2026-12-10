package com.soundsible.android

/** Queue positions are occurrence positions, regardless of repeated media IDs. */
internal object ProgramLaneOrder {
    fun playNext(current: Int): Int = current + 1

    fun afterRequests(current: Int, count: Int, isRequest: (Int) -> Boolean): Int {
        var index = playNext(current)
        while (index < count && isRequest(index)) index++
        return index
    }

    fun generatedToRemove(current: Int, count: Int, isGenerated: (Int) -> Boolean): List<Int> =
        (current + 1 until count).filter(isGenerated).asReversed()
}
