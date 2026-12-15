package cc.ninevibe.android.look

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory

/** The language resources the generator writes: valid XML, a JSON file per language, and the picker's list. */
class LanguageResourcesTest {
    private val res = File("src/main/res")
    private val folders get() = res.listFiles { f -> f.isDirectory && f.name.startsWith("values-") && File(f, "strings.xml").exists() }!!.toList()

    @Test fun everyStringsFileIsValidXmlAndHasNoFormatDrift() {
        val parse = DocumentBuilderFactory.newInstance().newDocumentBuilder()
        fun read(f: File): Map<String, String> {
            val doc = parse.parse(f); val nodes = doc.getElementsByTagName("string")
            return (0 until nodes.length).associate { nodes.item(it).attributes.getNamedItem("name").nodeValue to nodes.item(it).textContent }
        }
        fun formats(s: String) = Regex("%(?:\\d\\$)?([sd])").findAll(s).map { it.groupValues[1] }.toList().sorted()
        val en = read(File(res, "values/strings.xml"))
        assertTrue("24 translated languages plus aliases", folders.size >= 24)
        folders.forEach { dir ->
            val other = read(File(dir, "strings.xml"))
            other.forEach { (k, v) ->
                assertTrue("$k in ${dir.name} exists in English", en.containsKey(k))
                assertEquals("$k in ${dir.name} takes the same values", formats(en.getValue(k)), formats(v))
            }
        }
    }

    @Test fun theLocalesConfigListsTheLanguagesAndTheAppTextHasAFileForEach() {
        val config = File(res, "xml/locales_config.xml").readText()
        val tags = Regex("android:name=\"([^\"]+)\"").findAll(config).map { it.groupValues[1] }.toList()
        assertTrue("English is offered", tags.contains("en"))
        assertTrue("at least 24 languages", tags.size >= 24)
        val assets = File("src/main/assets/apptext")
        assertTrue(assets.isDirectory)
        tags.filter { it != "en" }.forEach { assertTrue("apptext/$it.json exists", File(assets, "$it.json").exists()) }
    }
}
