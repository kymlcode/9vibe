package cc.ninevibe.android.design

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import androidx.compose.ui.graphics.toArgb
import java.io.File

/** The design tokens and the icon table are checked against the iPhone's source, so a change on the iPhone has to be carried over. */
class DesignTokensTest {
    private fun sources(): File = listOf("../../ios/App/Sources", "../ios/App/Sources").map(::File).first { it.exists() }
    private fun swiftFiles() = sources().walkTopDown().filter { it.extension == "swift" }.toList()

    @Test fun theLaunchColoursAreTheIphones() {
        val json = File(sources(), "Resources/Assets.xcassets/LaunchBackground.colorset/Contents.json").readText()
        // Light first, then dark: components are written in blue, green, red order.
        val triples = Regex(""""blue" : "0x(\w+)", "green" : "0x(\w+)", "red" : "0x(\w+)"""").findAll(json).map { (it.groupValues[3] + it.groupValues[2] + it.groupValues[1]).toInt(16) }.toList()
        assertEquals(2, triples.size)
        assertEquals(0xFAF9F5, triples[0]); assertEquals(0xFAF9F5, VibeBrand.launchLight.toArgb() and 0xFFFFFF)
        assertEquals(0x141413, triples[1]); assertEquals(0x141413, VibeBrand.launchDark.toArgb() and 0xFFFFFF)
    }

    @Test fun everyRadiusTheIphoneUsesMostIsAToken() {
        val counts = HashMap<String, Int>()
        for (f in swiftFiles()) for (m in Regex("""cornerRadius: ([0-9.]+)""").findAll(f.readText())) counts.merge(m.groupValues[1], 1, Int::plus)
        val tokens = setOf(2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 14, 16, 20, 22, 24).map { it.toString() }.toSet()
        // Every radius used at least five times is a token (the rare ones, 1.2, 1.5, 2.5, 11.5 and 15, are drawn inline).
        for ((radius, n) in counts) if (n >= 5) assertTrue("radius $radius used $n times is not a token", radius in tokens)
        assertEquals(10f, VibeRadius.r10.value, 0f); assertEquals(24f, VibeRadius.group.value, 0f)
    }

    @Test fun theBundleHasNoFontOfItsOwn() {
        // The iPhone app bundles no font (SF is the system's): if that changes, the Android app has to bundle the same one.
        val plist = File(sources(), "../Info.plist")
        if (plist.exists()) assertTrue("UIAppFonts appeared in Info.plist", !plist.readText().contains("UIAppFonts"))
        assertTrue(swiftFiles().none { it.readText().contains(".custom(\"") })
    }

    @Test fun everySymbolNamedByLiteralHasAnAndroidIcon() {
        val named = HashSet<String>()
        val pattern = Regex("""(?:systemName|systemImage|systemSymbol): "([a-z][a-z0-9.]*)"""")
        for (f in swiftFiles()) for (m in pattern.findAll(f.readText())) named += m.groupValues[1]
        assertTrue("found ${named.size} symbols", named.size > 90)
        val missing = named.filterNot { it in VibeIcons.names }
        assertTrue("SF Symbols without an Android icon: $missing", missing.isEmpty())
    }
}
