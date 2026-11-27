package cloud.neko.app

import android.app.Application
import coil3.ImageLoader
import coil3.PlatformContext
import coil3.SingletonImageLoader
import coil3.disk.DiskCache
import coil3.disk.directory
import coil3.network.CacheStrategy
import coil3.network.NetworkRequest
import coil3.network.NetworkResponse
import coil3.network.okhttp.OkHttpNetworkFetcherFactory
import coil3.request.Options
import coil3.request.crossfade
import coil3.video.VideoFrameDecoder
import kotlinx.coroutines.launch

class NekoApp : Application(), SingletonImageLoader.Factory {
    override fun onCreate() {
        super.onCreate()
        Auth.init(this)
        Backup.init(this)
        FileShelf.init(this)
        // Pick LAN vs WAN on sign-in and whenever Wi-Fi/mobile data switches.
        val scope = kotlinx.coroutines.MainScope()
        scope.launch { Auth.session.collect { Route.refresh() } }
        getSystemService(android.net.ConnectivityManager::class.java).registerDefaultNetworkCallback(object : android.net.ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: android.net.Network) { Route.lan = null; scope.launch { Route.refresh() } }
            override fun onLost(network: android.net.Network) { Route.lan = null }
        })
    }

    // Thumbnails go through the same OkHttp client, so they carry the session token.
    override fun newImageLoader(context: PlatformContext) = ImageLoader.Builder(context)
        .components {
            add(OkHttpNetworkFetcherFactory(callFactory = { Api.http }, cacheStrategy = { OkOnly }))
            add(VideoFrameDecoder.Factory())
        }
        .diskCache { DiskCache.Builder().directory(cacheDir.resolve("thumbs")).maxSizeBytes(512L * 1024 * 1024).build() }
        .crossfade(true)
        .build()
}

// Coil keeps any response by default, so a "thumbnail not made yet" 404 would stick as a blank tile for good.
private object OkOnly : CacheStrategy {
    override suspend fun read(cacheResponse: NetworkResponse, networkRequest: NetworkRequest, options: Options) =
        if (cacheResponse.code in 200..299) CacheStrategy.ReadResult(cacheResponse) else CacheStrategy.ReadResult(networkRequest)
    override suspend fun write(cacheResponse: NetworkResponse?, networkRequest: NetworkRequest, networkResponse: NetworkResponse, options: Options) =
        if (networkResponse.code in 200..299) CacheStrategy.WriteResult(networkResponse) else CacheStrategy.WriteResult.DISABLED
}
