package cc.ninevibe.android.store

import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/** The list of paired computers, one JSON file, replaced whole on every change (write aside, then rename). */
class ComputerStore(private val dir: File) {
    private val file get() = File(dir, "computers.json")

    @Synchronized fun load(): List<Computer> = if (file.exists()) Computer.listFromJson(file.readText()) else emptyList()

    @Synchronized fun save(list: List<Computer>) {
        dir.mkdirs()
        val tmp = File(dir, "computers.json.tmp")
        tmp.writeText(Computer.listToJson(list))
        Files.move(tmp.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE)
    }
}
