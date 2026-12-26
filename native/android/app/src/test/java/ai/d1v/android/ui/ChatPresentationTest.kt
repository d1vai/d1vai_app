package ai.d1v.android.ui

import org.junit.Assert.*
import org.junit.Test

class ChatPresentationTest {
    @Test fun plainMessagesStayLiteral() {
        val text="Use <script> literally. See https://www.example.invalid.\n支持日本語と中文。"
        assertEquals(listOf(MessageBlock(text,false)),messageBlocks(text))
    }

    @Test fun completeAndStreamingFencesRetainReadabilityWithoutExecutingContent() {
        val text="Before\n```kotlin\nval x = 1\n\n```\nAfter\n```bash\nprintf hello"
        val blocks=messageBlocks(text)
        assertEquals(listOf(MessageBlock("Before",false),MessageBlock("val x = 1\n",true,"kotlin"),
            MessageBlock("After",false),MessageBlock("printf hello",true,"bash")),blocks)
    }

    @Test fun usageMeterNeverInventsUnknownLimits() {
        assertNull(finiteRatio(null,100))
        assertNull(finiteRatio(20,null))
        assertNull(finiteRatio(20,0))
        assertNull(finiteRatio(-1,100))
        assertEquals(.2f,finiteRatio(20,100)!!,0.0001f)
        assertEquals(1f,finiteRatio(200,100)!!,0.0001f)
    }

    @Test fun oversizedFinalRowUsesOnlyMeasuredBottomOffset() {
        assertEquals(0,tailItemOffset(itemSize=120,viewportEnd=500,afterPadding=16))
        assertEquals(416,tailItemOffset(itemSize=900,viewportEnd=500,afterPadding=16))
        assertEquals(Int.MAX_VALUE,tailItemOffset(itemSize=Int.MAX_VALUE,viewportEnd=-50,afterPadding=16))
    }

    @Test fun tailRequiresTheFinalItemAndItsActualBottom() {
        assertFalse(TailGeometry(200,100,0).nearEnd(72))
        assertFalse(TailGeometry(200,199,120).nearEnd(72))
        assertTrue(TailGeometry(200,199,60).nearEnd(72))
        assertFalse(TailGeometry(200,199,60).atEnd)
        assertTrue(TailGeometry(200,199,0).atEnd)
        assertTrue(TailGeometry(0,-1,Int.MAX_VALUE).atEnd)
    }
}
