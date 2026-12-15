package cc.ninevibe.android.browser

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** The port page's texts: every `br_` string exists in English and Chinese, takes the same values, and nothing is left empty. */
class BrowserStringsTest {
    private fun strings(dir: String): Map<String, String> {
        val file = File("src/main/res/$dir/strings.xml")
        assertTrue("${file.absolutePath} exists", file.exists())
        return Regex("<string name=\"(br_[a-z_]+)\">(.*?)</string>").findAll(file.readText()).associate { it.groupValues[1] to it.groupValues[2] }
    }

    private fun formats(s: String) = Regex("%\\d\\$[sd]").findAll(s).map { it.value }.toList()

    @Test fun everyEnglishTextHasAChineseOneWithTheSameValues() {
        val en = strings("values"); val zh = strings("values-b+zh+Hans")
        assertTrue("the port page has its strings", en.size >= 20)
        assertEquals(en.keys, zh.keys)
        en.forEach { (k, v) ->
            assertTrue("$k is empty", v.isNotBlank() && zh.getValue(k).isNotBlank())
            assertEquals("$k takes the same values", formats(v), formats(zh.getValue(k)))
        }
    }

    @Test fun theIphonesWordsAreTheOnesUsed() {
        val zh = strings("values-b+zh+Hans")
        // Taken from the iPhone's Localizable.xcstrings (zh-Hans).
        assertEquals("选择端口", zh["br_select_port"]); assertEquals("已允许的端口", zh["br_allowed_ports"])
        assertEquals("检测到的开发服务器", zh["br_detected_servers"]); assertEquals("常用开发端口", zh["br_common_ports"])
        assertEquals("运行中", zh["br_listening"]); assertEquals("未监听", zh["br_not_listening"])
        assertEquals("端口转发预览", zh["br_port_preview"]); assertEquals("管理端口白名单…", zh["br_manage_ports"])
    }
}
