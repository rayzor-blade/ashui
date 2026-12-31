package ashui.core.render;

import ashui.layout.DisplayList;
import ashui.layout.Element;
import ashui.layout.LayoutTree;
import ashui.layout.Node;
import gpu.BufferUsage;
import gpu.GpuBufferDescriptor;
import gpu.GpuDevice;
import gpu.GpuExtent3D;
import gpu.GpuInstance;
import gpu.GpuTexture;
import gpu.GpuTextureDescriptor;
import gpu.GpuTextureView;
import gpu.GpuTextureViewDescriptor;
import gpu.Power;
import gpu.TextureFormat;
import gpu.TextureUsage;

/**
	Draws a UI into GPU textures without a window: into a view the caller
	owns, into a fresh texture the caller can sample or copy in its own
	passes, or back to RGBA bytes. Tests, snapshots and a UI inside a host
	engine's frame all draw this way.

	It renders on the caller's device when given one, so a host engine can
	put the UI in its own textures; `create` makes a device of its own.
	Textures are in `format`; pick one without sRGB encoding, as colours
	are already sRGB. Blinc's `BlincApp` does the same.
**/
class Offscreen {
	public final device:GpuDevice;
	public final format:TextureFormat;

	/** What each frame is cleared to before drawing: `clear` is RGB, `clearAlpha` 0 to 1. **/
	public var clear = 0x000000;

	public var clearAlpha = 0.0;

	/**
		Device pixels per layout unit: the target's size over the size the UI
		is laid out at. Text is rasterized for it, so it is sharp on a dense
		display.
	**/
	public var scale = 1.0;

	/** The target texture's size in pixels, when it is not the size drawn at times `scale` rounded: a window's surface. **/
	public var targetWidth:Null<Int> = null;

	public var targetHeight:Null<Int> = null;

	/** Seconds the last `render` spent flushing, laying out, building the display list and encoding the draw. **/
	public var timings(default, null) = {
		flush: 0.0,
		layout: 0.0,
		list: 0.0,
		draw: 0.0
	};

	/** Drawn over every frame, in order, after the UI: a debugger's overlays. **/
	public final overlays:Array<FrameOverlay> = [];

	/** Opt-in native hit-map debugger, enabled by `ASHUI_HIT_MAP=1`. **/
	public final hitMap:Null<ashui.debug.HitOverlay> = ashui.debug.HitOverlay.fromEnvironment();

	/** Opt-in element inspector, enabled by `ASHUI_INSPECT=1`. **/
	public final inspector:Null<ashui.debug.InspectorOverlay> = ashui.debug.InspectorOverlay.fromEnvironment();

	final overlayList = new DisplayList();

	/** How many primitives the last frame drew. **/
	public var primitives(get, never):Int;

	final renderer:Renderer;
	final list = new DisplayList();
	// The rows the GPU copies out, 256-byte aligned: kept between reads of one size, never handed out.
	var padded:Null<haxe.io.Bytes>;

	inline function get_primitives():Int
		return list.count;

	/** How the last frame was drawn: `full`, `none`, or the part of the target drawn again (see `Renderer.drew`). **/
	public var drew(get, never):String;

	inline function get_drew():String
		return renderer.drew;

	/** The layers the last frame drew (see `Renderer.layerRecords`). **/
	public var layerRecords(get, never):Int;

	inline function get_layerRecords():Int
		return renderer.layerRecords;

	/** Whether a frame like the last but for a part of it is drawn as that part (see `Renderer.damage`). **/
	public var damage(get, set):Bool;

	inline function get_damage():Bool
		return renderer.damage;

	inline function set_damage(v:Bool):Bool
		return renderer.damage = v;

	/** Whether layer groups share passes (see `Renderer.batchLayers`). **/
	public var batchLayers(get, set):Bool;

	inline function get_batchLayers():Bool
		return renderer.batchLayers;

	inline function set_batchLayers(v:Bool):Bool
		return renderer.batchLayers = v;

	/** The groups the last frame drew in shared passes (see `Renderer.sharedLayers`). **/
	public var sharedLayers(get, never):Int;

	inline function get_sharedLayers():Int
		return renderer.sharedLayers;

	/** Whether only the rows of the records that changed are sent to the GPU each frame (see `Renderer.diffUpload`). **/
	public var diffUpload(get, set):Bool;

	inline function get_diffUpload():Bool
		return renderer.diffUpload;

	inline function set_diffUpload(v:Bool):Bool
		return renderer.diffUpload = v;

	/** An offscreen renderer on `device`, drawing into textures in `format`. **/
	public function new(device:GpuDevice, format:TextureFormat = Rgba8unorm) {
		this.device = device;
		this.format = format;
		renderer = new Renderer(device, format);
		if (hitMap != null)
			overlays.push(hitMap);
		if (inspector != null)
			overlays.push(inspector);
	}

	/** The size `@media` rules read when it is not the layout's, as a window's own size under a zoom. **/
	public var mediaWidth:Null<Int> = null;

	public var mediaHeight:Null<Int> = null;

	/** Whether a GPU error in a frame throws; a window turns it off, to report it once and keep drawing. **/
	public var strictErrors(get, set):Bool;

	inline function get_strictErrors():Bool
		return renderer.strict;

	inline function set_strictErrors(value:Bool):Bool
		return renderer.strict = value;

	/** The frames that had a GPU error while `strictErrors` was off. **/
	public var failedFrames(get, never):Int;

	inline function get_failedFrames():Int
		return renderer.failedFrames;

	/** An offscreen renderer on a device of its own. **/
	public static function create(format:TextureFormat = Rgba8unorm):Offscreen {
		var adapter = new GpuInstance().requestAdapter(Power.HighPerformance).await();
		return new Offscreen(ashui.core.render.Renderer.requestDevice(adapter), format);
	}

	/**
		Applies `root`'s pending changes, lays it out at `width` × `height`
		and draws it into `view`, a view of a texture in `format`.
	**/
	public function render(root:Element, view:GpuTextureView, width:Int, height:Int):Void {
		var t0 = haxe.Timer.stamp();
		// Before the flush, so @media rules for this size, and CSS just loaded or changed, apply in this frame.
		ashui.css.Css.setViewport(mediaWidth != null ? mediaWidth : width, mediaHeight != null ? mediaHeight : height);
		ashui.css.Css.update();
		root.tree.flush();
		var t1 = haxe.Timer.stamp();
		root.tree.computeLayout(root.node, width, height);
		var t2 = haxe.Timer.stamp();
		renderTree(root.tree, root.node, view, width, height);
		timings.flush = t1 - t0;
		timings.layout = t2 - t1;
	}

	/** Draws `root` of `tree`, already laid out, into `view`. **/
	public function renderTree(tree:LayoutTree, root:Node, view:GpuTextureView, width:Int, height:Int):Void {
		var t0 = haxe.Timer.stamp();
		list.update(tree, root, scale);
		var t1 = haxe.Timer.stamp();
		timings.list = t1 - t0;
		var pixelWidth = targetWidth != null ? targetWidth : Math.round(width * scale);
		var pixelHeight = targetHeight != null ? targetHeight : Math.round(height * scale);
		renderer.draw(list, view, width, height, (clear >> 16 & 0xff) / 255, (clear >> 8 & 0xff) / 255, (clear & 0xff) / 255, clearAlpha, pixelWidth,
			pixelHeight);
		for (overlay in overlays)
			overlay.draw(tree, root, width, height, element -> {
				element.tree.flush();
				element.tree.computeLayout(element.node, width, height);
				overlayList.update(element.tree, element.node, scale);
				renderer.draw(overlayList, view, width, height, 0, 0, 0, 0, pixelWidth, pixelHeight, true);
			});
		timings.draw = haxe.Timer.stamp() - t1;
	}

	/**
		`root` drawn as by `render` into a new texture in `format`, which the
		caller owns and destroys. It can be a render target again, sampled,
		or copied from.
	**/
	public function renderToTexture(root:Element, width:Int, height:Int):GpuTexture {
		var texture = createTexture(width, height);
		var view = texture.createView(new GpuTextureViewDescriptor());
		try {
			render(root, view, width, height);
		} catch (e:Dynamic) {
			view.destroy();
			texture.destroy();
			throw e;
		}
		view.destroy();
		return texture;
	}

	/** `root` drawn as by `render`, read back as `width * height * 4` RGBA bytes. **/
	public function renderToRgba8(root:Element, width:Int, height:Int):haxe.io.Bytes {
		var texture = renderToTexture(root, width, height);
		var pixels:haxe.io.Bytes;
		try {
			pixels = readRgba8(texture, width, height);
		} catch (e:Dynamic) {
			texture.destroy();
			throw e;
		}
		texture.destroy();
		return pixels;
	}

	/**
		One frame of an animated UI in time the caller keeps: advances every
		animation `dt` seconds (transitions, CSS animations, `animate-`
		classes, springs) on `scheduler`, `AnimationScheduler.main` unless
		given, and the theme's scheme transition, then draws `root` as
		`render` does. Stepping a fixed `dt` gives the same frames each run,
		for recording a UI to video or testing its motion frame by frame.
	**/
	public function renderAnimated(root:Element, view:GpuTextureView, width:Int, height:Int, dt:Float, ?scheduler:ashui.animation.AnimationScheduler):Void {
		advance(dt, scheduler);
		render(root, view, width, height);
	}

	/** As `renderAnimated`, read back as `width * height * 4` RGBA bytes. **/
	public function renderAnimatedToRgba8(root:Element, width:Int, height:Int, dt:Float, ?scheduler:ashui.animation.AnimationScheduler):haxe.io.Bytes {
		advance(dt, scheduler);
		return renderToRgba8(root, width, height);
	}

	/** Advances `scheduler`, or the main one, `dt` seconds, and the theme's scheme transition with it. **/
	public static function advance(dt:Float, ?scheduler:ashui.animation.AnimationScheduler):Void {
		if (dt > 0)
			(scheduler != null ? scheduler : ashui.animation.AnimationScheduler.main).tick(dt);
		var theme = ashui.theme.ThemeState.tryGet();
		if (theme != null)
			theme.tick();
	}

	/** A texture in `format` of `width` × `height` that can be drawn to, sampled and copied. **/
	public function createTexture(width:Int, height:Int):GpuTexture {
		var size = new GpuExtent3D(width);
		size.height(height);
		return device.texture(new GpuTextureDescriptor(size, format,
			GpuFlags.TEXTURE_RENDER_ATTACHMENT | GpuFlags.TEXTURE_BINDING | GpuFlags.TEXTURE_COPY_SRC));
	}

	/**
		The pixels of `texture`, a texture in `format` with `COPY_SRC`, as
		`width * height * 4` bytes in R, G, B, A order whatever the format's
		own order, rows packed. The bytes are new, unless `into` is given and
		is exactly that long: then they are written to `into`, which is
		returned, for a caller that reads many frames of one size and is done
		with each before it reads the next.
	**/
	public function readRgba8(texture:GpuTexture, width:Int, height:Int, ?into:haxe.io.Bytes):haxe.io.Bytes {
		// Buffer copies take rows a multiple of 256 bytes apart.
		var stride = (width * 4 + 255) & ~255;
		var readback = device.createBuffer(new GpuBufferDescriptor(stride * height, GpuFlags.BUFFER_MAP_READ | GpuFlags.BUFFER_COPY_DST));
		var encoder = device.encoder();
		encoder.copyTextureToBuffer(texture, readback, width, height, stride);
		encoder.submit(device.queue());
		device.mapBuffer(readback, 0, stride * height).await();
		if (padded == null || padded.length != stride * height)
			padded = haxe.io.Bytes.alloc(stride * height);
		readback.copyOut(0, padded, padded.length);
		readback.unmap();
		readback.destroy();
		var error = device.takeError();
		if (error != null)
			throw 'gpu error reading a texture back: $error';

		var row = width * 4;
		var out = into != null && into.length == row * height ? into : haxe.io.Bytes.alloc(row * height);
		for (y in 0...height)
			out.blit(y * row, padded, y * stride, row);
		if (format == Bgra8unorm || format == Bgra8unormSrgb) {
			var i = 0;
			while (i < out.length) {
				var b = out.get(i);
				out.set(i, out.get(i + 2));
				out.set(i + 2, b);
				i += 4;
			}
		}
		return out;
	}
}
