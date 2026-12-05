package tera.smoke

import java.nio.file.Files
import java.nio.file.Path
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlinx.coroutines.runBlocking
import uniffi.tera_core.FfiLocalNetworkRecord
import uniffi.tera_core.FfiTodayProjectionUpdate
import uniffi.tera_core.TeraAppException

class SearchAdmissionTests {
    @Test
    fun installedSupportingReadsPageThroughLocalCardsProfilesAndReplies(): Unit = runBlocking {
        val input = Path.of(System.getProperty("tera.smoke.supportingFixture"))
        val author = Files.readString(input.resolve("public-key.txt")).trimEnd()
        SmokeFixture(author).use { fixture ->
            for (name in listOf("runtime.sqlite", "private.sqlite")) {
                Files.copy(input.resolve(name), fixture.owner.resolve(name))
            }
            val context = FfiLocalNetworkRecord(1u, "nearby", "Nearby", listOf("wss://relay.example"), null, emptyList(), 1uL)
            val runtime = fixture.runtime()
            try {
                val first = runtime.phase1SearchPage(context, "garden", 1u, UNIX_S, null, "UTC")
                val root = assertNotNull(first.results.single().card)
                assertEquals("Garden new", root.content)
                val next = assertNotNull(first.nextCursor)
                val failure = assertFailsWith<TeraAppException.Failure> {
                    runtime.phase1SearchPage(context, "different", 1u, null, next, null)
                }
                assertEquals("today_cursor_invalid", failure.report.code)
                val remainder = runtime.phase1SearchPage(context, "Garden", 2u, null, next, null)
                assertEquals("Garden old", remainder.results.first().card?.content)
                assertEquals("Garden fixture", remainder.results.last().profile?.name)
                assertNull(remainder.nextCursor)

                val me = runtime.phase1MePage(context, 1u, UNIX_S, null, "UTC")
                assertEquals(author, me.snapshot.publicKey)
                assertEquals(listOf("Garden new"), me.snapshot.cards.map { it.content })
                val older = runtime.phase1MePage(context, 1u, null, assertNotNull(me.nextCursor), null)
                assertEquals(listOf("Garden old"), older.snapshot.cards.map { it.content })
                assertNull(older.nextCursor)

                assertEquals(8, root.thread.size)
                val replies = runtime.phase1TodayThreadPage(context, 8u, assertNotNull(root.threadNextCursor))
                assertEquals(root.cardId, replies.cardId)
                assertEquals(2, replies.items.size)
                assertEquals((0 until 10).map { "Reply $it" }.toSet(), (root.thread + replies.items).map { it.content }.toSet())
                assertNull(replies.nextCursor)
            } finally {
                runtime.shutdown()
                runtime.close()
            }
        }
    }

    @Test
    fun installedSearchPreservesTypedByteAdmissionAndClosedPrecedence(): Unit = runBlocking {
        SmokeFixture().use { fixture ->
            val runtime = fixture.runtime()
            val context = FfiLocalNetworkRecord(1u, "nearby", "Nearby", listOf("wss://relay.example"), null, emptyList(), 1uL)
            try {
                val authors = (0 until 4096).map { it.toString(16).padStart(64, '0') }
                val maximum = context.copy(followedAuthors = authors)
                assertEquals(authors, runtime.phase1LocalNetwork(maximum).followedAuthors)
                for (invalidAuthors in listOf(
                    authors + 4096.toString(16).padStart(64, '0'),
                    listOf("a".repeat(64), "a".repeat(64)),
                    listOf("A".repeat(64)), listOf("x".repeat(262_145)),
                )) {
                    val failure = assertFailsWith<TeraAppException.Failure> {
                        runtime.phase1Search(context.copy(followedAuthors = invalidAuthors), "carrot", 20u, UNIX_S, "UTC")
                    }
                    assertEquals("invalid_local_network", failure.report.code)
                    assertFalse(failure.report.retryable)
                    assertEquals(listOf("correct_input"), failure.report.recoveryActions)
                }
                runtime.phase1RefreshToday(context, UNIX_S, FfiTodayProjectionUpdate.REBUILD)
                for (query in listOf(
                    "x".repeat(257), "é".repeat(128) + "a",
                    " ".repeat(1_048_576) + "carrots", "x".repeat(1_048_576),
                    "   ", "\ncarrots", "carrots\u0000", "İ".repeat(86),
                )) {
                    val failure = assertFailsWith<TeraAppException.Failure> {
                        runtime.phase1Search(context, query, 20u, UNIX_S, "UTC")
                    }
                    assertEquals("today_invalid_request", failure.report.code)
                    assertFalse(failure.report.retryable)
                    assertEquals(listOf("correct_input"), failure.report.recoveryActions)
                }
                for (query in listOf("x".repeat(256), "é".repeat(128), "İ".repeat(85) + "a", "  CARROT  ")) {
                    assertTrue(runtime.phase1Search(context, query, 20u, UNIX_S, "UTC").isEmpty())
                }
                runtime.shutdown()
                val failure = assertFailsWith<TeraAppException.Failure> {
                    runtime.phase1Search(context, "x".repeat(257), 20u, UNIX_S, "UTC")
                }
                assertEquals("client_closed", failure.report.code)
            } finally {
                runtime.shutdown()
                runtime.close()
            }
        }
    }
}
