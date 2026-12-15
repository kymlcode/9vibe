package cc.ninevibe.android.account

import cc.ninevibe.android.account.hero.HeroPalette
import cc.ninevibe.android.account.hero.HeroPixelScene
import cc.ninevibe.android.account.hero.HeroRaster
import cc.ninevibe.android.account.hero.HeroScore
import cc.ninevibe.android.account.hero.HeroStage
import cc.ninevibe.android.account.hero.HeroTypewriter
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class HeroTest {
    @Test fun theLoopWrapsWithoutASeam() {
        assertEquals(0.0, HeroScore.wrap(HeroScore.LOOP), 1e-9)
        assertEquals(HeroScore.LOOP - 0.5, HeroScore.wrap(-0.5), 1e-9)
    }

    @Test fun everyScenePicturesSomethingAtEveryStepForBothThemes() {
        for (light in listOf(false, true)) for (beat in 0 until HeroScore.BEAT_COUNT) for (step in 0 until HeroPixelScene.STEPS) {
            val scene = HeroPixelScene(beat, step, HeroPalette(light))
            assertEquals(HeroPixelScene.WIDTH * HeroPixelScene.HEIGHT, scene.pixels.size)
            assertTrue("beat $beat step $step is empty", scene.pixels.any { it != 0 })
            assertTrue(scene.pixels.all { it == 0 || (it ushr 24) == 255 })
        }
    }

    @Test fun theTextIsTypedThenHeldThenDeleted() {
        val start = HeroTypewriter.moment(0, 0.0, 10, 8)
        assertEquals(0, start.typed1 + start.typed2)
        val held = HeroTypewriter.moment(0, 2.0, 10, 8)
        assertEquals(10, held.typed1); assertEquals(8, held.typed2); assertEquals(4, held.small)
        val gone = HeroTypewriter.moment(0, HeroScore.BEAT_SECONDS - 0.06, 10, 8)
        assertEquals(0, gone.typed1 + gone.typed2)
        val half = HeroTypewriter.moment(0, 0.36, 10, 8)
        assertTrue(half.typed1 + half.typed2 in 1..17)
    }

    @Test fun aLayoutOfAPhoneKeepsTheStackInsideTheStageAndTheKeysOnScreen() {
        val stage = HeroStage()
        stage.lay(411.0, 900.0, 80.0, 520.0)
        val l = stage.layout
        assertTrue(l.dockY > l.textY && l.textY > l.vignetteY)
        assertTrue(l.tileX.first() - l.tileSize / 2 >= 0 && l.tileX.last() + l.tileSize / 2 <= 411)
        assertTrue(l.pipsY < 900)
    }

    @Test fun aTapOnTheStageJumpsToTheNextSceneAndAKeyLightsItsAgent() {
        val stage = HeroStage()
        stage.lay(411.0, 900.0, 80.0, 520.0)
        stage.advance(0.5, 0.0)
        stage.pointer(HeroStage.Pointer.Down, 200.0, 150.0); stage.pointer(HeroStage.Pointer.Up, 200.0, 150.0)
        assertEquals(1, stage.advance(0.5, 0.016).beat)
        val l = stage.layout
        stage.pointer(HeroStage.Pointer.Down, l.tileX[3], l.dockY)
        val frame = stage.advance(0.5, 0.016)
        assertTrue(frame.act[3] > 0.9 && frame.pressed[3])
    }

    @Test fun theRasterFillsTheGridAndTheKeysAreDrawn() {
        val stage = HeroStage()
        stage.lay(411.0, 900.0, 80.0, 520.0)
        val frame = stage.advance(1.0, 0.0)
        val raster = HeroRaster()
        val palette = HeroPalette(false)
        raster.draw(stage, frame, palette, HeroPixelScene(frame.beat, 3, palette).pixels, null)
        assertEquals(Math.ceil(411.0 / stage.layout.cell).toInt() * Math.ceil(900.0 / stage.layout.cell).toInt(), raster.argb.size)
        assertTrue(raster.argb.all { (it ushr 24) == 255 })
        assertTrue(raster.argb.toSet().size > 8)
    }
}
