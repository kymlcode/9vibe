package cc.ninevibe.android.files

import cc.ninevibe.android.conversation.resolveWorkspacePath
import org.junit.Assert.assertEquals
import org.junit.Test

/** The pure rules behind the files browser and the file chips of the conversation. */
class FilesRulesTest {
    @Test fun breadcrumbsOfAUnixPathStartAtTheRootAndAccumulate() {
        assertEquals(listOf("/" to "/", "Users" to "/Users", "me" to "/Users/me", "src" to "/Users/me/src"), breadcrumbs("/Users/me/src"))
        assertEquals(listOf("/" to "/"), breadcrumbs("/"))
        assertEquals(emptyList<Pair<String, String>>(), breadcrumbs(""))
    }

    @Test fun breadcrumbsOfAWindowsPathKeepTheirSeparator() {
        assertEquals(listOf("C:" to "C:", "Users" to "C:\\Users", "me" to "C:\\Users\\me"), breadcrumbs("C:\\Users\\me"))
    }

    @Test fun theLeafIsTheLastNonEmptyComponent() {
        assertEquals("notes.md", leafOf("/a/b/notes.md"))
        assertEquals("b", leafOf("/a/b/"))
        assertEquals("C", leafOf("A\\B\\C"))
        assertEquals("/", leafOf("/"))
    }

    @Test fun aMentionIsRelativeToTheSessionFolderUnlessItIsAbsolute() {
        assertEquals("/abs/file.txt", resolveWorkspacePath("/abs/file.txt", "/proj"))
        assertEquals("/proj/src/a.kt", resolveWorkspacePath("src/a.kt", "/proj"))
        assertEquals("/proj/src/a.kt", resolveWorkspacePath("  src/a.kt ", "/proj/"))
        assertEquals("src/a.kt", resolveWorkspacePath("src/a.kt", null))
        assertEquals("src/a.kt", resolveWorkspacePath("src/a.kt", ""))
    }
}
