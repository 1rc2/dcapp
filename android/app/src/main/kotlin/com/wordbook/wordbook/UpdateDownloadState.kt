package com.wordbook.wordbook

import android.content.Context
import android.os.Handler
import android.os.Looper
import org.json.JSONArray
import org.json.JSONObject

/**
 * 更新下载的任务参数：来源顺序、落盘位置、校验值与进度起点。
 *
 * 由 Dart 侧在建任务时一次性给出，之后原生自己负责换源与续传，
 * 进程被杀后从 SharedPreferences 里读回来接着下。
 */
data class UpdateDownloadSpec(
    val sources: List<String>,
    val path: String,
    val sha1: String,
    val size: Long,
    val startSource: Int,
    val title: String,
)

/** 状态口径与 Dart 的 UpdateDownloadStatus 一一对应（key 必须一致）。 */
enum class UpdateDownloadStatus(val key: String) {
    IDLE("idle"),
    DOWNLOADING("downloading"),
    PAUSED("paused"),
    VERIFYING("verifying"),
    READY("readyToInstall"),
    FAILED("failed"),
    CANCELLED("cancelled");

    /** 正在占用下载线程的状态：进程重启后这些状态必须降级成「已暂停」。 */
    val isActive: Boolean
        get() = this == DOWNLOADING || this == VERIFYING

    companion object {
        fun fromKey(key: String?): UpdateDownloadStatus =
            entries.firstOrNull { it.key == key } ?: IDLE
    }
}

/**
 * 下载状态的内存 + 落盘存储，以及给 Flutter 的事件派发。
 *
 * 为什么不放在 Service 里：Service 被杀之后进程里还活着的只有静态状态，
 * 冷启动时要靠落盘数据把「下到哪儿了」捡回来，所以读写和 Service 分开。
 */
object UpdateDownloadState {
    private const val PREFS = "wordbook_update_download"
    private const val KEY_SPEC = "spec"
    private const val KEY_SNAPSHOT = "snapshot"

    private val listeners = LinkedHashSet<(Map<String, Any?>) -> Unit>()
    private val mainHandler = Handler(Looper.getMainLooper())

    @Volatile
    private var cached: Map<String, Any?>? = null

    @Volatile
    private var lastPersistAt = 0L

    fun listen(listener: (Map<String, Any?>) -> Unit) {
        synchronized(listeners) { listeners.add(listener) }
    }

    fun unlisten(listener: (Map<String, Any?>) -> Unit) {
        synchronized(listeners) { listeners.remove(listener) }
    }

    /** 当前状态；服务没在跑而落盘状态还写着「下载中」时，降级成「已暂停」。 */
    fun snapshot(context: Context): Map<String, Any?> {
        val stored = cached ?: readSnapshot(context)
        if (stored == null) {
            return mapOf(
                "status" to UpdateDownloadStatus.IDLE.key,
                "received" to 0,
                "total" to 0,
                "speed" to 0.0,
                "sourceIndex" to 0,
                "sourceCount" to 1,
                "updatedAt" to System.currentTimeMillis(),
            )
        }
        if (UpdateDownloadService.isAlive) return stored
        val status = UpdateDownloadStatus.fromKey(stored["status"] as? String)
        if (!status.isActive) return stored
        // 进程被系统杀掉过：磁盘上的字节还在，但任务肯定不在跑了。
        return stored + mapOf(
            "status" to UpdateDownloadStatus.PAUSED.key,
            "speed" to 0.0,
            "message" to "下载被系统中断，进度已保留，可以继续。",
            "updatedAt" to System.currentTimeMillis(),
        )
    }

    /** 与服务/通知栏保持一致的状态出口（同时落盘 + 通知 Dart）。 */
    fun publish(
        context: Context,
        status: UpdateDownloadStatus,
        received: Long,
        total: Long,
        speed: Double,
        sourceIndex: Int,
        sourceCount: Int,
        sha1: String,
        path: String?,
        message: String?,
        kind: String?,
        forcePersist: Boolean,
    ) {
        val snapshot = mapOf(
            "status" to status.key,
            "received" to received,
            "total" to total,
            "speed" to speed,
            "sourceIndex" to sourceIndex,
            "sourceCount" to sourceCount,
            "sha1" to sha1,
            "path" to path,
            "message" to message,
            "kind" to kind,
            "updatedAt" to System.currentTimeMillis(),
        )
        cached = snapshot
        val now = System.currentTimeMillis()
        // 进度事件约 2Hz，落盘节流到 1s，避免把闪存写坏。
        if (forcePersist || status != UpdateDownloadStatus.DOWNLOADING || now - lastPersistAt >= 1000) {
            lastPersistAt = now
            writeSnapshot(context, snapshot)
        }
        dispatch(snapshot)
    }

    private fun dispatch(snapshot: Map<String, Any?>) {
        val current = synchronized(listeners) { listeners.toList() }
        if (current.isEmpty()) return
        mainHandler.post { current.forEach { listener -> runCatching { listener(snapshot) } } }
    }

    fun saveSpec(context: Context, spec: UpdateDownloadSpec) {
        val json = JSONObject().apply {
            put("sources", JSONArray(spec.sources))
            put("path", spec.path)
            put("sha1", spec.sha1)
            put("size", spec.size)
            put("startSource", spec.startSource)
            put("title", spec.title)
        }
        prefs(context).edit().putString(KEY_SPEC, json.toString()).apply()
    }

    fun loadSpec(context: Context): UpdateDownloadSpec? {
        val raw = prefs(context).getString(KEY_SPEC, null) ?: return null
        return runCatching {
            val json = JSONObject(raw)
            val sources = mutableListOf<String>()
            val array = json.optJSONArray("sources") ?: JSONArray()
            for (index in 0 until array.length()) {
                val url = array.optString(index)
                if (url.isNotEmpty()) sources.add(url)
            }
            if (sources.isEmpty()) return null
            UpdateDownloadSpec(
                sources = sources,
                path = json.getString("path"),
                sha1 = json.getString("sha1"),
                size = json.optLong("size"),
                startSource = json.optInt("startSource"),
                title = json.optString("title", "应用更新"),
            )
        }.getOrNull()
    }

    /** 取消/清理任务：连参数一起删掉，避免下次误续传。 */
    fun clear(context: Context) {
        cached = mapOf(
            "status" to UpdateDownloadStatus.IDLE.key,
            "received" to 0,
            "total" to 0,
            "speed" to 0.0,
            "sourceIndex" to 0,
            "sourceCount" to 1,
            "updatedAt" to System.currentTimeMillis(),
        )
        prefs(context).edit().remove(KEY_SPEC).remove(KEY_SNAPSHOT).apply()
        dispatch(cached!!)
    }

    private fun readSnapshot(context: Context): Map<String, Any?>? {
        val raw = prefs(context).getString(KEY_SNAPSHOT, null) ?: return null
        return runCatching {
            val json = JSONObject(raw)
            mapOf(
                "status" to json.optString("status", UpdateDownloadStatus.IDLE.key),
                "received" to json.optLong("received"),
                "total" to json.optLong("total"),
                "speed" to json.optDouble("speed", 0.0),
                "sourceIndex" to json.optInt("sourceIndex"),
                "sourceCount" to json.optInt("sourceCount", 1),
                "sha1" to json.optString("sha1"),
                "path" to json.optString("path").takeIf { it.isNotEmpty() },
                "message" to json.optString("message").takeIf { it.isNotEmpty() },
                "kind" to json.optString("kind").takeIf { it.isNotEmpty() },
                "updatedAt" to json.optLong("updatedAt", System.currentTimeMillis()),
            )
        }.getOrNull()
    }

    private fun writeSnapshot(context: Context, snapshot: Map<String, Any?>) {
        val json = JSONObject().apply {
            put("status", snapshot["status"])
            put("received", snapshot["received"])
            put("total", snapshot["total"])
            put("speed", snapshot["speed"])
            put("sourceIndex", snapshot["sourceIndex"])
            put("sourceCount", snapshot["sourceCount"])
            put("sha1", snapshot["sha1"])
            put("path", snapshot["path"] ?: "")
            put("message", snapshot["message"] ?: "")
            put("kind", snapshot["kind"] ?: "")
            put("updatedAt", snapshot["updatedAt"])
        }
        prefs(context).edit().putString(KEY_SNAPSHOT, json.toString()).apply()
    }

    private fun prefs(context: Context) =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
}
