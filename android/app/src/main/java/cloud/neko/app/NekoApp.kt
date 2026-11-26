package cloud.neko.app

import android.app.Application
import coil3.ImageLoader
import coil3.PlatformContext
import coil3.SingletonImageLoader
import coil3.disk.DiskCache
import coil3.disk.directory
import coil3.network.okhttp.OkHttpNetworkFetcherFactory
import coil3.request.crossfade
import coil3.video.VideoFrameDecoder

class NekoApp : Application(), SingletonImageLoader.Factory {
    override fun onCreate() {
        super.onCreate()
        Auth.init(this)
        Backup.init(this)
    }

    // Thumbnails go through the same OkHttp client, so they carry the session token.
    override fun newImageLoader(context: PlatformContext) = ImageLoader.Builder(context)
        .components {
            add(OkHttpNetworkFetcherFactory(callFactory = { Api.http }))
            add(VideoFrameDecoder.Factory())
        }
        .diskCache { DiskCache.Builder().directory(cacheDir.resolve("thumbs")).maxSizeBytes(512L * 1024 * 1024).build() }
        .crossfade(true)
        .build()
}
