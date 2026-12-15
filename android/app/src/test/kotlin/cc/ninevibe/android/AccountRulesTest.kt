package cc.ninevibe.android

import cc.ninevibe.android.model.AccountRules
import cc.ninevibe.android.store.Computer
import cc.ninevibe.transport.auth.AuthLinkedHost
import cc.ninevibe.transport.auth.AuthUser
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class AccountRulesTest {
    private fun host(head: String, online: Boolean?, seen: Long, qr: Long? = 1, auto: Boolean? = null) =
        AuthLinkedHost(head, head, 1, seen, firstQrPairedAt = qr, online = online, canAutoConnect = auto)

    private fun computer(head: String) = Computer("id-$head", head, "https://a.example", head, "x", "e", null, null, 1)
    private fun user(first: Long?) = AuthUser("u", null, false, null, null, "active", 1, first)

    @Test fun onlyHostsThatPassedTheFirstScanAreConnectable() {
        val list = listOf(host("a", true, 1), host("b", true, 1, qr = null), host("c", true, 1, qr = null, auto = true), host("d", true, 1, auto = false))
        assertEquals(listOf("a", "c"), AccountRules.connectable(list).map { it.apiKeyHead })
    }

    @Test fun orderIsOnlineFirstThenNewest() {
        val list = listOf(host("old", true, 1), host("off", false, 99), host("new", true, 5))
        assertEquals(listOf("new", "old", "off"), AccountRules.connectOrder(list).map { it.apiKeyHead })
    }

    @Test fun unpairedLeavesOutWhatThePhoneHas() {
        assertEquals(listOf("b"), AccountRules.unpaired(listOf(host("a", true, 1), host("b", true, 1)), listOf(computer("a"))).map { it.apiKeyHead })
    }

    @Test fun aComputerWithItsKeyIsNotMintedAgain() {
        val a = host("a", true, 1)
        assertTrue(AccountRules.needsConnect(a, emptyList()) { "t" })
        assertFalse(AccountRules.needsConnect(a, listOf(computer("a"))) { "tail" })
        assertTrue(AccountRules.needsConnect(a, listOf(computer("a"))) { null })
        assertTrue(AccountRules.needsConnect(a, listOf(computer("a"))) { "" })
    }

    @Test fun anAccountIsPreviouslyPairedByAFirstScanOrALinkedHost() {
        assertFalse(AccountRules.isAccountPreviouslyPaired(null, listOf(host("a", true, 1))))
        assertFalse(AccountRules.isAccountPreviouslyPaired(user(null), emptyList()))
        assertTrue(AccountRules.isAccountPreviouslyPaired(user(5), emptyList()))
        assertTrue(AccountRules.isAccountPreviouslyPaired(user(null), listOf(host("a", true, 1))))
    }

    @Test fun nameStampSurvivesTheStoreFormatAndOldFilesReadAsZero() {
        val c = computer("a").copy(nameUpdatedAt = 1_700_000_005_000)
        assertEquals(c, Computer.fromJson(c.toJson()))
        assertEquals(1_700_000_005_000, c.touchedAt)
        val old = computer("a").toJson()
        assertFalse(old.has("nameUpdatedAt"))
        assertEquals(0L, Computer.fromJson(old)!!.nameUpdatedAt)
    }

    private fun mint(head: String, ed: String, x: String) = cc.ninevibe.transport.auth.CloudConnectMint(head, "Mac", "https://t.example", cc.ninevibe.transport.auth.AuthHostKeys(ed, x), "boot", 1, false)
    private val boot = cc.ninevibe.transport.Credentials.CloudBootstrap("t", "pk", 1, "sig")

    @Test fun aRetriedMintIsAcceptedOnlyForTheSameHeadAndExactlyThePinnedKeys() {
        val c = computer("sk-aaaaaaaa-bbbbbbbb")        // pinned keys "e" (Ed25519) and "x"
        val grant = AccountRules.cloudGrant(c, mint(c.apiKeyHead, "e", "x"), boot)
        assertEquals("https://t.example", grant.tunnelUrl); assertEquals(boot, grant.bootstrap)
        for (bad in listOf(mint(c.apiKeyHead, "other", "x"), mint(c.apiKeyHead, "e", "other"), mint("sk-zzzzzzzz-bbbbbbbb", "e", "x"))) {
            try { AccountRules.cloudGrant(c, bad, boot); throw AssertionError("accepted a mint for other keys") } catch (_: cc.ninevibe.android.model.CloudKeysChangedException) {}
        }
        assertTrue(AccountRules.mintMatchesPinned(c, mint(c.apiKeyHead, "e", "x")))
        assertFalse(AccountRules.mintMatchesPinned(c, mint(c.apiKeyHead, "", "")))
    }
}
