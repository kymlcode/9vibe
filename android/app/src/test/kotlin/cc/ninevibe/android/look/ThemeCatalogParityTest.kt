package cc.ninevibe.android.look

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** The palettes of `ThemeCatalog.kt` are the iPhone's: this reads `TerminalSettings.swift` and compares every id, name and colour. */
class ThemeCatalogParityTest {
    private val swift: String = run {
        val candidates = listOf("../../ios/App/Sources/Model/TerminalSettings.swift", "../ios/App/Sources/Model/TerminalSettings.swift")
        candidates.map(::File).first { it.exists() }.readText()
    }

    private fun hex(s: String) = s.trim().removePrefix("0x").toInt(16)
    private fun hexes(s: String) = Regex("0x[0-9A-Fa-f]{6}").findAll(s).map { hex(it.value) }.toList()

    @Test fun terminalThemesMatchTheIphone() {
        val body = swift.substringAfter("static let catalog: [TerminalTheme] = [").substringBefore("\n    ]\n")
        val pattern = Regex(
            """TerminalTheme\(\s*id: "([^"]+)", name: "([^"]+)", family: "([^"]+)", isLight: (true|false),\s*background: (0x\w+), surface: (0x\w+), surfaceElevated: (0x\w+), border: (0x\w+),\s*foreground: (0x\w+), muted: (0x\w+), accent: (0x\w+), selection: (0x\w+),\s*ansi: \[([^\]]*)\]""",
        )
        val parsed = pattern.findAll(body).toList()
        assertEquals("the iPhone has 18 terminal themes", 18, parsed.size)
        assertEquals(parsed.size, TerminalTheme.catalog.size)
        parsed.forEachIndexed { i, m ->
            val g = m.groupValues
            val t = TerminalTheme.catalog[i]
            assertEquals(g[1], t.id); assertEquals(g[2], t.name); assertEquals(g[3], t.family); assertEquals(g[4] == "true", t.isLight)
            assertEquals(t.id, hex(g[5]), t.background); assertEquals(t.id, hex(g[6]), t.surface); assertEquals(t.id, hex(g[7]), t.surfaceElevated)
            assertEquals(t.id, hex(g[8]), t.border); assertEquals(t.id, hex(g[9]), t.foreground); assertEquals(t.id, hex(g[10]), t.muted)
            assertEquals(t.id, hex(g[11]), t.accent); assertEquals(t.id, hex(g[12]), t.selection)
            assertEquals(t.id, hexes(g[13]), t.ansi)
            assertEquals(16, t.ansi.size)
        }
        assertEquals(13, TerminalTheme.catalog.count { !it.isLight })
        assertEquals(5, TerminalTheme.catalog.count { it.isLight })
    }

    @Test fun nativeCliPalettesAndDefaultsMatchTheIphone() {
        fun palette(name: String) = hexes(swift.substringAfter("static let $name: [UInt32] = [").substringBefore("]"))
        assertEquals(palette("nativeCLIDarkANSI"), TerminalTheme.NATIVE_DARK_ANSI)
        assertEquals(palette("nativeCLILightANSI"), TerminalTheme.NATIVE_LIGHT_ANSI)
        assertEquals(hex(swift.substringAfter("static let nativeCLIDarkForeground: UInt32 = ").substringBefore("\n")), TerminalTheme.NATIVE_DARK_FOREGROUND)
        assertEquals(hex(swift.substringAfter("static let nativeCLILightForeground: UInt32 = ").substringBefore("\n")), TerminalTheme.NATIVE_LIGHT_FOREGROUND)
        assertEquals(swift.substringAfter("static let defaultNightID = \"").substringBefore("\""), TerminalTheme.DEFAULT_NIGHT_ID)
        assertEquals(swift.substringAfter("static let defaultDayID = \"").substringBefore("\""), TerminalTheme.DEFAULT_DAY_ID)
        assertTrue(TerminalTheme.byId(TerminalTheme.DEFAULT_NIGHT_ID) != null && TerminalTheme.byId(TerminalTheme.DEFAULT_DAY_ID) != null)
    }

    @Test fun appPresetsMatchTheIphone() {
        val body = swift.substringAfter("struct AppThemePreset").substringAfter("static let catalog: [AppThemePreset] = [")
        val blocks = Regex("""AppThemePreset\(\s*id: "([^"]+)",\s*name: "([^"]+)",""").findAll(body).toList()
        assertEquals(6, blocks.size)
        assertEquals(blocks.map { it.groupValues[1] }, AppThemePreset.catalog.map { it.id })
        blocks.forEachIndexed { i, m ->
            val end = blocks.getOrNull(i + 1)?.range?.first ?: body.length
            val text = body.substring(m.range.first, end)
            val preset = AppThemePreset.catalog[i]
            assertEquals(m.groupValues[2], preset.name)
            fun theme(label: String, dayNight: AppTheme): AppTheme {
                val after = text.substringAfter("$label: ")
                if (after.startsWith(".day")) return AppTheme.Day
                if (after.startsWith(".night")) return AppTheme.Night
                val inner = after.substringAfter("AppTheme(").substringBefore(")")
                val v = Regex("""(\w+): (true|false|0x\w+)""").findAll(inner).associate { it.groupValues[1] to it.groupValues[2] }
                return AppTheme(v["isLight"] == "true", hex(v["background"]!!), hex(v["surface"]!!), hex(v["surfaceElevated"]!!), hex(v["border"]!!), hex(v["foreground"]!!), hex(v["muted"]!!), hex(v["accent"]!!))
            }
            fun spec(label: String): PreviewSpec {
                val inner = text.substringAfter("$label: PreviewSpec(").substringBefore(")")
                val v = Regex("""(\w+): (0x\w+)""").findAll(inner).associate { it.groupValues[1] to hex(it.groupValues[2]) }
                return PreviewSpec(v["canvas"]!!, v["card"]!!, v["accent"]!!, v["messageAction"]!!, v["userBubble"]!!, v["subtleStrong"]!!, v["primaryDot"]!!)
            }
            assertEquals(preset.id, theme("light", AppTheme.Day), preset.light)
            assertEquals(preset.id, theme("dark", AppTheme.Night), preset.dark)
            assertEquals(preset.id, spec("lightPreview"), preset.lightPreview)
            assertEquals(preset.id, spec("darkPreview"), preset.darkPreview)
        }
        assertEquals("t3-code", AppThemePreset.DEFAULT_ID)
    }

    @Test fun preservingNativeColoursUsesTheNativePaletteOfTheThemesKind() {
        val dark = TerminalTheme.byId("dracula")!!
        val light = TerminalTheme.byId(TerminalTheme.DEFAULT_DAY_ID)!!
        assertEquals(TerminalTheme.NATIVE_DARK_ANSI, dark.effectiveAnsi(true))
        assertEquals(dark.ansi, dark.effectiveAnsi(false))
        assertEquals(TerminalTheme.NATIVE_LIGHT_ANSI, light.effectiveAnsi(true))
        assertEquals(TerminalTheme.NATIVE_LIGHT_FOREGROUND, light.effectiveForeground(true))
        assertEquals(light.foreground, light.effectiveForeground(false))
        assertEquals("an index the palette lacks falls back to the accent", dark.accent, dark.previewColor(99, true))
    }
}
