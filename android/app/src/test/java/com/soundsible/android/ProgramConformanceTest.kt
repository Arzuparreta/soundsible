package com.soundsible.android

import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Test
import java.util.UUID

class ProgramConformanceTest {
    private data class Entry(val ref: String, val lane: String, val occurrence: UUID = UUID.randomUUID())

    @Test
    fun sharedQueueVectors() {
        val resource = checkNotNull(javaClass.classLoader?.getResourceAsStream("program/queue-vectors.json"))
        val vectors = JSONObject(resource.bufferedReader().use { it.readText() })
        assertEquals(1, vectors.getInt("version"))
        val cases = vectors.getJSONArray("cases")
        for (index in 0 until cases.length()) {
            val vector = cases.getJSONObject(index)
            val name = vector.getString("name")
            fun entries(key: String, lane: String): List<Entry> = refs(vector, key).map { Entry(it, lane) }
            val queue = (entries("context", "context") + entries("generated", "generated")).toMutableList()
            val appendAt = ProgramLaneOrder.afterRequests(0, queue.size) { queue[it].lane == "manual" }
            queue.addAll(appendAt, entries("queued", "manual"))
            val nextAt = ProgramLaneOrder.playNext(0)
            queue.addAll(nextAt, entries("next", "manual"))
            val current = vector.getInt("advance")
            val occurrence = queue[current].occurrence

            assertEquals(name, refs(vector, "beforeStop"), queue.map { it.ref })
            assertEquals(name, queue.size, queue.map { it.occurrence }.toSet().size)
            ProgramLaneOrder.generatedToRemove(current, queue.size) { queue[it].lane == "generated" }
                .forEach { queue.removeAt(it) }
            assertEquals(name, refs(vector, "afterStop"), queue.map { it.ref })
            assertEquals(name, occurrence, queue[current].occurrence)
        }
    }

    private fun refs(vector: JSONObject, field: String): List<String> {
        val values = vector.getJSONArray(field)
        return List(values.length()) { values.getString(it) }
    }
}
