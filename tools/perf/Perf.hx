import ashui.animation.Keyframes;
import ashui.core.render.Offscreen;
import ashui.draw.DrawContext;
import ashui.draw.Stroke;
import ashui.input.Scroll;
import ashui.layout.Element;
import ashui.layout.LayoutTree;
import ashui.reactive.Owner;
import ashui.reactive.Signal;
import ashui.theme.ThemeState;
import ashui.theme.themes.DefaultTheme;
import ashui.ui.Div;
import ashui.ui.Ref;
import gpu.GpuTextureViewDescriptor;

/**
	Per-frame cost of fixed scenes, drawn offscreen with a fixed 60 Hz clock.
	`PERF_SCENE` picks one of `redraw`, `spinners`, `cards`, `fades`, `scroll`, `lines`;
	`PERF_FRAMES` the frames measured (300), `PERF_CARDS` the cards of
	`cards` (200), `PERF_SYNC` how many frames are drawn before the GPU is
	waited for (2, about what a window holds; more piles up unfinished frames
	and inflates the footprint), `PERF_FOOTPRINT=1` adds footprint's table. Prints one `perf` line with the
	median and 95th percentile milliseconds of each stage, the process CPU
	time and Haxe allocation per frame, and the footprint. Run it through
	tools/perf/run.sh.
**/
class Perf {
	static inline var WIDTH = 1200;
	static inline var HEIGHT = 800;
	static inline var SCALE = 2;
	static inline var WARMUP = 60;

	static function env(name:String, fallback:String):String {
		var value = Sys.getEnv(name);
		return value == null || value == "" ? fallback : value;
	}

	static function footprintKb():Int {
		var p = new sys.io.Process("sh", ["-c", "footprint -p $PPID 2>/dev/null | grep -m1 -o 'Footprint: [0-9.]* [KMG]B'"]);
		var parts = p.stdout.readAll().toString().split(" ");
		p.close();
		if (parts.length < 3)
			return 0;
		var unit = StringTools.startsWith(parts[2], "G") ? 1048576 : StringTools.startsWith(parts[2], "M") ? 1024 : 1;
		return Std.int(Std.parseFloat(parts[1]) * unit);
	}

	static function main() {
		ThemeState.init(DefaultTheme.bundle(), Dark);
		var scene = env("PERF_SCENE", "redraw");
		var frames = Std.parseInt(env("PERF_FRAMES", "300"));
		var pane = new Ref<Div>();
		var time = Signal.make(0.0);

		function row(i:Int):Element
			return <div class="flex-row gap-2 shrink-0"><text class="text-sm">${"Row " + i}</text><text class="text-sm text-secondary">detail text</text></div>;

		function card(i:Int):Element
			return <div class="bg-surface-elevated rounded-lg p-2" width={108} height={34}><text class="text-xs">${"Card " + i}</text></div>;

		function moving(i:Int):Element
			return <div opacity={Keyframes.pulse()} transform={Keyframes.pingScale()} class="bg-surface-elevated rounded-lg p-2" width={52} height={30}><text class="text-xs">${"C" + i}</text></div>;

		function fading(i:Int):Element
			return <div opacity={Keyframes.pulse()} class="bg-surface-elevated rounded-lg p-2" width={52} height={30}><text class="text-xs">${"C" + i}</text></div>;

		function spinner():Element
			return <div transform={Keyframes.spin()} class="bg-primary rounded-md" width={28} height={28}></div>;

		function lines(ctx:DrawContext):Void {
			var t = time.get();
			for (line in 0...20) {
				var path = new ashui.draw.Path();
				for (i in 0...200) {
					var x = i * 5.8;
					var y = 18 + line * 36 + Math.sin(i * 0.09 + t * 3 + line) * 14;
					if (i == 0)
						path.moveTo(x, y)
					else
						path.lineTo(x, y);
				}
				ctx.strokePath(path, new Stroke(2), ashui.types.Brush.solid(0x7cc4ff));
			}
		}

		var build:Void->Element = switch scene {
			case "redraw": () -> <div class="bg-background p-4 flex-row flex-wrap gap-2" width={WIDTH} height={HEIGHT}>${[for (i in 0...200) card(i)]}</div>;
			case "spinners": () -> <div class="bg-background p-4 flex-row flex-wrap gap-2" width={WIDTH} height={HEIGHT}>${[for (i in 0...3) spinner()]}${[for (i in 0...100) card(i)]}</div>;
			case "cards": () -> <div class="bg-background p-4 flex-row flex-wrap gap-2" width={WIDTH} height={HEIGHT}>${[for (i in 0...Std.parseInt(env("PERF_CARDS", "200"))) moving(i)]}</div>;
			case "fades": () -> <div class="bg-background p-4 flex-row flex-wrap gap-2" width={WIDTH} height={HEIGHT}>${[for (i in 0...200) fading(i)]}</div>;
			case "scroll": () -> <div class="bg-background p-4" width={WIDTH} height={HEIGHT}><div ref={pane} height={760} width={1160} class="flex-col overflow-y-auto">${[for (i in 0...2000) row(i)]}</div></div>;
			case "lines": () -> <div class="bg-background p-4" width={WIDTH} height={HEIGHT}><canvas width={1160} height={760} draw={lines} /></div>;
			default: throw 'unknown PERF_SCENE $scene';
		}

		var offscreen = Offscreen.create();
		offscreen.scale = SCALE;
		offscreen.clear = 0x0e1420;
		var texture = offscreen.createTexture(WIDTH * SCALE, HEIGHT * SCALE);
		var view = texture.createView(new GpuTextureViewDescriptor());
		var tree = new LayoutTree();
		var root:Element = Owner.root(tree, _ -> build());

		var names = ["tick", "flush", "list", "draw", "total"];
		var samples = [for (_ in names) []];
		var allocated = 0.0, cpu = 0.0;
		var first:Null<haxe.io.Bytes> = null;

		for (frame in 0...WARMUP + frames) {
			if (scene == "scroll" && frame > 0)
				Scroll.of(pane.get().node).scrollTo(0, (frame % 600) * 7);
			var measured = frame >= WARMUP;
			var a0 = hl.Gc.stats().totalAllocated;
			var c0 = Sys.cpuTime();
			var t0 = haxe.Timer.stamp();
			time.set(frame / 60);
			Offscreen.advance(1 / 60);
			var t1 = haxe.Timer.stamp();
			ashui.css.Css.setViewport(WIDTH, HEIGHT);
			ashui.css.Css.update();
			tree.flush();
			tree.computeLayout(root.node, WIDTH, HEIGHT);
			var t2 = haxe.Timer.stamp();
			offscreen.renderTree(tree, root.node, view, WIDTH, HEIGHT);
			var t3 = haxe.Timer.stamp();
			if (measured) {
				var listSeconds = offscreen.timings.list;
				samples[0].push((t1 - t0) * 1000);
				samples[1].push((t2 - t1) * 1000);
				samples[2].push(listSeconds * 1000);
				samples[3].push((t3 - t2 - listSeconds) * 1000);
				samples[4].push((t3 - t0) * 1000);
				cpu += Sys.cpuTime() - c0;
				allocated += hl.Gc.stats().totalAllocated - a0;
			}
			// Reading one pixel back, outside the timed part, keeps the GPU's queue from growing without bound.
			if (frame % Std.parseInt(env("PERF_SYNC", "2")) == 0)
				offscreen.readRgba8(texture, 1, 1);
			if (frame == WARMUP)
				first = offscreen.readRgba8(texture, WIDTH * SCALE, HEIGHT * SCALE);
		}
		var last = offscreen.readRgba8(texture, WIDTH * SCALE, HEIGHT * SCALE);
		if (env("PERF_FOOTPRINT", "") != "") Sys.command("sh", ["-c", "footprint -p $PPID | head -30 >&2"]);

		var out = [];
		for (i in 0...names.length) {
			var s = samples[i];
			s.sort(Reflect.compare);
			out.push('${names[i]}=${round(s[s.length >> 1])}/${round(s[Std.int(s.length * 0.95)])}');
		}
		Sys.println('perf scene=$scene frames=$frames ${out.join(" ")} cpu_ms=${round(cpu * 1000 / frames)} alloc_kb=${round(allocated / frames / 1024)} footprint_mb=${Math.round(footprintKb() / 1024)} primitives=${offscreen.primitives} changed=${first.compare(last) != 0}');
	}

	static function round(v:Float):Float
		return Math.round(v * 100) / 100;
}
