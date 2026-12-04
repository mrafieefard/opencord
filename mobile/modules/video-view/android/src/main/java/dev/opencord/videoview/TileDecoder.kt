package dev.opencord.videoview

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Log
import android.view.Surface
import java.nio.BufferOverflowException
import java.nio.ByteBuffer
import java.util.ArrayDeque
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/**
 * One tile's hardware decoder: H.264 access units in, pictures drawn
 * straight into the tile's [surface]. MediaCodec runs in async mode on its
 * own thread; the core's threads only copy bytes into a pooled buffer
 * ([obtain], [submit]) and return.
 *
 * Pictures are decoded in the order they came. Until the first keyframe,
 * and after a picture was lost (the pool ran out, the codec failed), the
 * decoder drops pictures and asks for a keyframe ([onKeyframeNeeded]). A
 * keyframe with a new SPS (another layer, another size) reconfigures the
 * codec first.
 */
internal class TileDecoder(
  private val surface: Surface,
  name: String,
  private val onKeyframeNeeded: () -> Unit,
  private val onVideoSize: (width: Int, height: Int) -> Unit = { _, _ -> },
) : MediaCodec.Callback() {
  private class Entry {
    var buffer: ByteBuffer = EMPTY
    var size = 0
    var presentationUs = 0L
    var keyframe = false
  }

  private val thread = HandlerThread(name).apply { start() }
  private val handler = Handler(thread.looper) { message ->
    if (message.what == FEED) feed()
    true
  }

  // Guards the pool, the queue and the flags below, between the core's
  // threads and the decoder's.
  private val lock = Any()
  private val free = ArrayDeque<Entry>(POOL).apply { repeat(POOL) { add(Entry()) } }
  private val lent = ArrayList<Entry>(POOL)
  private val queued = ArrayDeque<Entry>(POOL)
  private val timestamps = Timestamps()
  private var waitingForKeyframe = true
  // When a keyframe was last asked for in this gap; 0 when none was. A
  // request can be lost, so a decoder still waiting asks again, at most
  // once in ASK_AGAIN_NS (the desktop's receiver asks on every lost picture).
  private var keyframeAskedNs = 0L
  private var stopped = false

  // The decoder's thread only.
  private var codec: MediaCodec? = null
  // The access unit taken from the queue and waiting for a codec input.
  private var current: Entry? = null
  private var sps: ByteArray? = null
  private val inputs = IntArray(INPUTS)
  private var inputsHead = 0
  private var inputsCount = 0

  /** For tests: how many times a codec was configured, and pictures drawn. */
  @Volatile var configurations = 0
    private set

  @Volatile var rendered = 0
    private set

  @Volatile var videoWidth = 0
    private set

  @Volatile var videoHeight = 0
    private set

  /** For tests: the codec is released and nothing more is drawn. */
  @Volatile var released = false
    private set

  /**
   * A buffer of at least [size] bytes for the next access unit, or null when
   * it is dropped: the decoder stopped, or it waits for a keyframe and this
   * isn't one. Hand it back with [submit].
   */
  fun obtain(keyframe: Boolean, size: Int): ByteBuffer? {
    var ask = false
    val entry: Entry?
    synchronized(lock) {
      if (stopped) return null
      if (keyframe) {
        // Everything queued before a keyframe can go when the pool is out.
        if (free.isEmpty()) while (queued.isNotEmpty()) free.add(queued.poll()!!)
      } else if (waitingForKeyframe || free.isEmpty()) {
        if (!waitingForKeyframe) Log.w(TAG, "a tile's pictures backed up: it waits for a keyframe")
        waitingForKeyframe = true
        ask = askNow()
      }
      entry = if (keyframe || !waitingForKeyframe) free.poll() else null
      if (entry == null && keyframe) {
        // Every buffer is lent: even this keyframe is lost.
        Log.w(TAG, "a tile's pictures backed up: a keyframe was lost")
        waitingForKeyframe = true
        ask = askNow()
      }
      if (entry != null) {
        if (entry.buffer.capacity() < size) entry.buffer = ByteBuffer.allocateDirect(roundUp(size))
        entry.buffer.clear()
        lent.add(entry)
      }
    }
    if (ask) onKeyframeNeeded()
    return entry?.buffer
  }

  /** The access unit [obtain] lent [buffer] for, filled: queues it for the codec. */
  fun submit(buffer: ByteBuffer, keyframe: Boolean, timestamp90k: Int, size: Int) {
    synchronized(lock) {
      val index = lent.indexOfFirst { it.buffer === buffer }
      if (index < 0) return
      val entry = lent.removeAt(index)
      if (stopped || size > buffer.capacity()) {
        free.add(entry)
        return
      }
      entry.size = size
      entry.keyframe = keyframe
      entry.presentationUs = timestamps.micros(timestamp90k)
      if (keyframe) {
        waitingForKeyframe = false
        keyframeAskedNs = 0L
      }
      queued.add(entry)
    }
    if (!handler.hasMessages(FEED)) handler.sendEmptyMessage(FEED)
  }

  /**
   * Stops and releases the codec, waiting until it has: once this returns,
   * nothing is drawn into [surface] again. Call it before the surface goes.
   */
  fun stop() {
    synchronized(lock) {
      if (stopped) return
      stopped = true
      while (queued.isNotEmpty()) free.add(queued.poll()!!)
    }
    val done = CountDownLatch(1)
    val release = Runnable {
      releaseCodec()
      current?.let { recycle(it) }
      released = true
      done.countDown()
    }
    if (Looper.myLooper() == thread.looper) release.run() else handler.postAtFrontOfQueue(release)
    if (!done.await(STOP_WAIT_MS, TimeUnit.MILLISECONDS)) Log.w(TAG, "a tile's decoder took too long to stop")
    thread.quitSafely()
  }

  // The decoder's thread from here on.

  private fun feed() {
    while (true) {
      val entry = current ?: synchronized(lock) { if (stopped) null else queued.poll() } ?: return
      current = entry
      if (entry.keyframe && !configureFor(entry)) {
        recycle(entry)
        dropUntilKeyframe()
        return
      }
      val codec = codec
      if (codec == null) {
        // Nothing to decode with before a keyframe made the codec.
        recycle(entry)
        continue
      }
      if (inputsCount == 0) return // onInputBufferAvailable feeds it
      val index = inputs[inputsHead]
      inputsHead = (inputsHead + 1) % INPUTS
      inputsCount--
      try {
        val input = codec.getInputBuffer(index) ?: throw IllegalStateException("no input buffer")
        input.clear()
        val source = entry.buffer
        source.limit(entry.size).position(0)
        input.put(source)
        val flags = if (entry.keyframe) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0
        codec.queueInputBuffer(index, 0, entry.size, entry.presentationUs, flags)
      } catch (error: IllegalStateException) {
        failed(error)
      } catch (_: BufferOverflowException) {
        Log.w(TAG, "an access unit of ${entry.size} bytes is larger than the codec's input")
        // The input was taken from the codec: give it back empty, or the
        // codec runs out of inputs one overflow at a time.
        try {
          codec.queueInputBuffer(index, 0, 0, entry.presentationUs, 0)
        } catch (error: IllegalStateException) {
          failed(error)
        }
        dropUntilKeyframe()
      } finally {
        recycle(entry)
      }
    }
  }

  private fun recycle(entry: Entry) {
    if (current === entry) current = null
    synchronized(lock) { free.add(entry) }
  }

  /** Makes the codec for this keyframe's SPS, or keeps it when the SPS is the same. */
  private fun configureFor(entry: Entry): Boolean {
    val buffer = entry.buffer
    val foundSps = H264.find(buffer, entry.size, H264.SPS)
    if (foundSps < 0) return codec != null
    if (codec != null && H264.same(buffer, H264.start(foundSps), H264.end(foundSps), sps)) return true
    val newSps = H264.copy(buffer, H264.start(foundSps), H264.end(foundSps))
    val foundPps = H264.find(buffer, entry.size, H264.PPS)
    val size = H264.size(newSps) ?: run {
      Log.w(TAG, "a keyframe's SPS could not be read")
      return false
    }
    val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, size.first, size.second)
    // Room for a large keyframe: a byte per pixel is far above the bitrates' worst.
    format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, maxOf(size.first * size.second, entry.size, 65_536))
    format.setByteBuffer("csd-0", withStartCode(newSps))
    if (foundPps >= 0) format.setByteBuffer("csd-1", withStartCode(H264.copy(buffer, H264.start(foundPps), H264.end(foundPps))))
    return try {
      val codec = codec ?: MediaCodec.createDecoderByType(MediaFormat.MIMETYPE_VIDEO_AVC).also { codec = it }
      // A call shows each picture as it comes: no holding pictures back
      // for reordering, where the decoder can do that.
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
        codec.codecInfo.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_AVC)
          .isFeatureSupported(MediaCodecInfo.CodecCapabilities.FEATURE_LowLatency)
      ) {
        format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
      }
      if (sps != null) codec.stop() // a new size: the same codec again
      inputsHead = 0
      inputsCount = 0
      codec.setCallback(this, handler)
      codec.configure(format, surface, null, 0)
      codec.setVideoScalingMode(MediaCodec.VIDEO_SCALING_MODE_SCALE_TO_FIT_WITH_CROPPING)
      codec.start()
      sps = newSps
      configurations++
      Log.i(TAG, "a tile's decoder configured for ${size.first}x${size.second}")
      true
    } catch (error: Exception) {
      Log.w(TAG, "a tile's decoder could not be configured: ${error.javaClass.simpleName}")
      releaseCodec()
      false
    }
  }

  private fun failed(error: Exception) {
    val kind = (error as? MediaCodec.CodecException)?.errorCode ?: error.javaClass.simpleName
    Log.w(TAG, "a tile's decoder failed ($kind): it waits for a keyframe")
    releaseCodec()
    dropUntilKeyframe()
  }

  // Under the lock: whether to ask for a keyframe now.
  private fun askNow(): Boolean {
    val now = System.nanoTime()
    if (keyframeAskedNs != 0L && now - keyframeAskedNs < ASK_AGAIN_NS) return false
    keyframeAskedNs = now
    return true
  }

  private fun dropUntilKeyframe() {
    var ask: Boolean
    synchronized(lock) {
      while (queued.isNotEmpty()) free.add(queued.poll()!!)
      waitingForKeyframe = true
      ask = !stopped && askNow()
    }
    if (ask) onKeyframeNeeded()
  }

  private fun releaseCodec() {
    val codec = codec ?: return
    this.codec = null
    sps = null
    inputsCount = 0
    try {
      codec.stop()
    } catch (_: IllegalStateException) {
    }
    codec.release()
  }

  override fun onInputBufferAvailable(codec: MediaCodec, index: Int) {
    if (codec !== this.codec || inputsCount == INPUTS) return
    inputs[(inputsHead + inputsCount) % INPUTS] = index
    inputsCount++
    feed()
  }

  override fun onOutputBufferAvailable(codec: MediaCodec, index: Int, info: MediaCodec.BufferInfo) {
    if (codec !== this.codec) return
    try {
      // Drawn as soon as it's decoded: a call shows the newest picture. A
      // picture on a surface may say 0 bytes; only an empty end of stream
      // has nothing to draw.
      val draw = info.size > 0 || info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM == 0
      codec.releaseOutputBuffer(index, draw)
      if (draw) rendered++
    } catch (error: IllegalStateException) {
      failed(error)
    }
  }

  override fun onOutputFormatChanged(codec: MediaCodec, format: MediaFormat) {
    if (codec !== this.codec) return
    var width = format.getInteger(MediaFormat.KEY_WIDTH)
    var height = format.getInteger(MediaFormat.KEY_HEIGHT)
    if (format.containsKey(CROP_RIGHT) && format.containsKey(CROP_LEFT)) {
      width = format.getInteger(CROP_RIGHT) - format.getInteger(CROP_LEFT) + 1
      height = format.getInteger(CROP_BOTTOM) - format.getInteger(CROP_TOP) + 1
    }
    codec.setVideoScalingMode(MediaCodec.VIDEO_SCALING_MODE_SCALE_TO_FIT_WITH_CROPPING)
    videoWidth = width
    videoHeight = height
    onVideoSize(width, height)
  }

  override fun onError(codec: MediaCodec, error: MediaCodec.CodecException) {
    if (codec !== this.codec) return
    failed(error)
  }

  companion object {
    private const val TAG = "OpencordVideo"
    private const val FEED = 1

    /**
     * Access units waiting for the codec; more, and it drops to the next
     * keyframe. About a second at 30 fps: making or reconfiguring a codec (a
     * new layer's size) takes a few hundred milliseconds, and the pictures
     * that come meanwhile must wait, not cost a keyframe.
     */
    const val POOL = 32
    private const val INPUTS = 32
    const val ASK_AGAIN_NS = 1_000_000_000L
    private const val STOP_WAIT_MS = 2000L
    private const val CROP_LEFT = "crop-left"
    private const val CROP_RIGHT = "crop-right"
    private const val CROP_TOP = "crop-top"
    private const val CROP_BOTTOM = "crop-bottom"
    private val EMPTY: ByteBuffer = ByteBuffer.allocateDirect(0)

    // Buffers grow in 16 KB steps, so a slightly larger picture doesn't allocate.
    private fun roundUp(size: Int): Int = ((size + 0x3FFF) / 0x4000) * 0x4000

    private fun withStartCode(nal: ByteArray): ByteBuffer =
      ByteBuffer.allocate(nal.size + 4).put(byteArrayOf(0, 0, 0, 1)).put(nal).apply { flip() }
  }
}
