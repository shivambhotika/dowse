package com.dowsemac.companion

import android.os.Build
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.wrapContentHeight
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.GenericShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp

private val Front = RoundedCornerShape(18.dp)
private val Tilt = listOf(-7f, 1f, 8f)
private val Drop = listOf(4, -6, 6)
private val Side = listOf(-43, 0, 43)

/** The back of the folder, with its tab on the left. */
private val FolderBack = GenericShape { size, _ ->
    val d = size.height / 122f
    val c = 16 * d; val tab = 14 * d; val t = size.width * 0.40f
    moveTo(0f, c); quadraticBezierTo(0f, 0f, c, 0f); lineTo(t - 10 * d, 0f)
    cubicTo(t + 2 * d, 0f, t + 2 * d, tab, t + 14 * d, tab)
    lineTo(size.width - c, tab); quadraticBezierTo(size.width, tab, size.width, tab + c)
    lineTo(size.width, size.height - c); quadraticBezierTo(size.width, size.height, size.width - c, size.height)
    lineTo(c, size.height); quadraticBezierTo(0f, size.height, 0f, size.height - c); close()
}

/**
 * A folder made of tinted glass. [papers] holds up to three small pictures of real files; null draws a blank page.
 * Android 12 and later blur the papers behind the front. Older phones get a stronger tint, so no text shows through sharply.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun GlassFolder(
    name: String, count: Int, icon: ImageVector, color: Color, papers: List<ImageBitmap?>,
    modifier: Modifier = Modifier, dueNote: String? = null, onLongClick: (() -> Unit)? = null, onClick: () -> Unit
) {
    val dark = isSystemInDarkTheme()
    val reduced = rememberReducedMotion()
    val touch = remember { MutableInteractionSource() }
    val pressed by touch.collectIsPressedAsState()
    val rise by animateDpAsState(if (pressed && !reduced) (-12).dp else 0.dp, if (reduced) DowseMotion.calm() else DowseMotion.lift(), label = "papers")
    val scale by animateFloatAsState(if (pressed && !reduced) 0.97f else 1f, DowseMotion.press(), label = "press")
    val shade = if (dark) Color.Black else Color.White
    val canBlur = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S
    val files = if (count == 1) "1 file" else "$count files"

    Column(
        modifier = modifier
            .graphicsLayer { scaleX = scale; scaleY = scale }
            .clip(RoundedCornerShape(24.dp))
            .combinedClickable(interactionSource = touch, indication = null, role = Role.Button, onLongClickLabel = "More", onLongClick = onLongClick, onClick = onClick)
            .padding(10.dp)
    ) {
        Column(Modifier.clearAndSetSemantics { contentDescription = listOfNotNull(name, files, dueNote).joinToString(", ") }, verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Box(Modifier.fillMaxWidth().height(158.dp), contentAlignment = Alignment.BottomCenter) {
                Box(Modifier.fillMaxWidth().height(122.dp).background(
                    Brush.verticalGradient(listOf(lerp(color, shade, if (dark) 0.30f else 0.35f), lerp(color, shade, 0.5f))), FolderBack))
                Papers(papers, color, Modifier.offset(y = rise))
                Box(Modifier.fillMaxWidth().height(84.dp).clip(Front).background(lerp(color, shade, if (dark) 0.25f else 0.45f)), contentAlignment = Alignment.BottomCenter) {
                    // These blurred copies do not move with the real papers, so pressing never blurs again.
                    if (canBlur) Papers(papers, color, Modifier.blur(7.dp))
                    Box(Modifier.fillMaxSize().background(lerp(color, shade, if (dark) 0.25f else 0.45f).copy(alpha = if (!canBlur) 0.94f else if (dark) 0.58f else 0.50f)))
                    Box(Modifier.fillMaxSize().background(Brush.verticalGradient(0f to Color.White.copy(alpha = if (dark) 0.13f else 0.35f), 0.5f to Color.Transparent)))
                    Box(Modifier.fillMaxSize().border(1.dp, Brush.verticalGradient(listOf(Color.White.copy(alpha = if (dark) 0.45f else 0.95f), Color.White.copy(alpha = 0.06f))), Front))
                    Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.Bottom) {
                        Icon(icon, contentDescription = null, tint = if (dark) Color.White else lerp(color, Color.Black, 0.55f), modifier = Modifier.size(20.dp))
                        Spacer(Modifier.weight(1f))
                        if (dueNote != null) {
                            Text(dueNote, color = DowseColors.OnOre, fontSize = 11.sp, fontWeight = FontWeight.SemiBold, maxLines = 1,
                                modifier = Modifier.background(DowseColors.OreFillDark, CircleShape).padding(horizontal = 8.dp, vertical = 3.dp))
                        }
                    }
                }
            }
            Column(Modifier.padding(horizontal = 4.dp)) {
                Text(name, style = MaterialTheme.typography.titleSmall, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(files, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
    }
}

@Composable
private fun Papers(papers: List<ImageBitmap?>, color: Color, modifier: Modifier) {
    val shown = papers.take(3)
    // Taller than the front panel on purpose: it keeps its full height there and is cut at the top.
    Box(modifier.fillMaxWidth().wrapContentHeight(Alignment.Bottom, unbounded = true).height(158.dp), contentAlignment = Alignment.BottomCenter) {
        shown.forEachIndexed { i, picture ->
            val spot = if (shown.size == 1) 1 else i
            Box(
                Modifier.offset(x = Side[spot].dp, y = (-24 + Drop[spot]).dp).graphicsLayer { rotationZ = Tilt[spot] }
                    .shadow(4.dp, RoundedCornerShape(6.dp)).requiredSize(72.dp, 93.dp).background(Color(0xFFF7F7F7))
            ) {
                if (picture != null) Image(picture, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize())
                else Column(Modifier.padding(8.dp), verticalArrangement = Arrangement.spacedBy(5.dp)) {
                    Box(Modifier.width(28.dp).height(5.dp).background(color.copy(alpha = 0.8f), CircleShape))
                    listOf(50, 56, 42, 52, 34).forEach { Box(Modifier.width(it.dp).height(3.dp).background(Color.Black.copy(alpha = 0.18f), CircleShape)) }
                }
            }
        }
    }
}
