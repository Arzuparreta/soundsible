package com.soundsible.android

import org.junit.Assert.*
import org.junit.Test
import java.nio.ByteBuffer
import java.nio.ByteOrder

class ProgramPcmRingTest {
    private fun pcmBuffer(vararg values: Int) = ByteBuffer.allocate(values.size * 2).order(ByteOrder.LITTLE_ENDIAN).apply {
        values.forEach { putShort(it.toShort()) }
        flip()
    }

    @Test fun writeAndReadWrapAroundPreservingSampleOrder() {
        val ring = ProgramPcmRing(16) // 4 stereo frames = 8 shorts
        val first = pcmBuffer(1, 2, 3, 4, 5, 6)
        assertEquals(12, ring.write(first, 4))
        assertEquals(12, ring.queuedBytes)
        assertFalse(first.hasRemaining())

        val out1 = ShortArray(4)
        ring.read(out1, 4)
        assertArrayEquals(shortArrayOf(1, 2, 3, 4), out1)
        assertEquals(4, ring.queuedBytes)

        val second = pcmBuffer(7, 8, 9, 10, 11, 12, 13, 14)
        assertEquals(12, ring.write(second, 4))
        assertEquals(16, ring.queuedBytes)
        assertEquals(4, second.remaining())

        val out2 = ShortArray(8)
        ring.read(out2, 8)
        assertArrayEquals(shortArrayOf(5, 6, 7, 8, 9, 10, 11, 12), out2)
        assertEquals(0, ring.queuedBytes)
    }

    @Test fun clearResetsCapacityAndDiscardsBufferedSamples() {
        val ring = ProgramPcmRing(8)
        val input = pcmBuffer(10, 20, 30, 40)
        assertEquals(8, ring.write(input, 4))
        assertEquals(8, ring.queuedBytes)

        ring.clear()
        assertEquals(0, ring.queuedBytes)

        val next = pcmBuffer(-100, 100)
        assertEquals(4, ring.write(next, 4))
        val out = ShortArray(2)
        ring.read(out, 2)
        assertArrayEquals(shortArrayOf(-100, 100), out)
    }
}
