import ashui.core.render.Offscreen;
import ashui.layout.LayoutTree;
import ashui.reactive.Owner;
import ashui.types.Brush;
import ashui.types.Style;
import ashui.types.Transform;
import gpu.GpuTextureViewDescriptor;

/**
	Layer groups drawn in shared passes look as each does in passes of its own. Two renderers on one device draw one
	tree, one sharing and one not: faded groups apart, overlapping, turned and scaled, one inside another, and ones
	with a blur or a drop shadow, which take passes of their own.
**/
class LayerBatchPixels {
	static var checks = 0;

	static function check(what:String, ok:Bool, ?detail:Dynamic):Void {
		if (!ok)
			throw what + (detail == null ? "" : ' ($detail)');
		checks++;
		Sys.println('ok   $what');
	}

	static function main():Void {
		ashui.theme.ThemeState.init(ashui.theme.themes.DefaultTheme.bundle(), Light);
		var tree = new LayoutTree(), dispose = () -> {};
		var root = Owner.root(tree, stop -> {
			dispose = stop;
			function card(x:Int, y:Int, color:Int, label:String)
				return <div position={Absolute} left={x} top={y} width={56} height={34} opacity={0.6} bg={Brush.solid(color)} class="rounded-lg p-1">
					<text class="text-xs text-white">${label}</text>
				</div>;
			function turned(x:Int)
				return <div position={Absolute} left={x} top={70} width={56} height={34} opacity={0.6} transform={Transform.rotation(20)}
					bg={Brush.solid(0x16a34a)} class="rounded-lg p-1"><text class="text-xs text-white">turn</text></div>;
			return <div width={320} height={240} class="bg-background">
				${[for (i in 0...4) card(8 + i * 76, 8, 0x2563eb, "apart " + i)]}
				${[for (i in 0...4) card(8 + i * 34, 56 + i * 8, 0xdc2626, "over " + i)]}
				${[for (i in 0...3) turned(170 + i * 48)]}
				<div position={Absolute} left={10} top={160} width={90} height={60} opacity={0.6} bg={Brush.solid(0xdc2626)}>
					${card(8, 14, 0x2563eb, "inner")}
				</div>
				${card(120, 160, 0x2563eb, "before")}
				<div position={Absolute} left={130} top={170} width={56} height={34} opacity={0.6} class="blur-sm bg-primary"></div>
				${card(140, 180, 0x2563eb, "after")}
				<div position={Absolute} left={220} top={160} width={56} height={34} opacity={0.6} class="drop-shadow-lg bg-primary rounded-lg"></div>
				${card(230, 196, 0x2563eb, "last")}
			</div>;
		});
		var shared = Offscreen.create(), single = new Offscreen(shared.device, shared.format);
		shared.clearAlpha = single.clearAlpha = 1.0;
		shared.clear = single.clear = 0xffffff;
		shared.batchLayers = true;
		single.batchLayers = false;
		shared.damage = single.damage = false;
		for (scale in [1, 2]) {
			shared.scale = single.scale = scale;
			var width = 320 * scale, height = 240 * scale;
			var a = shared.createTexture(width, height), b = shared.createTexture(width, height);
			var viewA = a.createView(new GpuTextureViewDescriptor()), viewB = b.createView(new GpuTextureViewDescriptor());
			// Twice: the second frame draws into layers and bind groups the first made.
			for (frame in 0...2) {
				shared.render(root, viewA, 320, 240);
				single.render(root, viewB, 320, 240);
				var pa = shared.readRgba8(a, width, height), pb = single.readRgba8(b, width, height);
				var worst = 0, differing = 0;
				for (i in 0...pa.length) {
					var d = Std.int(Math.abs(pa.get(i) - pb.get(i)));
					if (d > 0)
						differing++;
					if (d > worst)
						worst = d;
				}
				check('${scale}x frame $frame: shared passes draw as separate ones do', worst == 0, 'worst difference $worst in $differing bytes');
			}
			viewA.destroy();
			viewB.destroy();
			a.destroy();
			b.destroy();
		}
		check("groups shared passes in one renderer and not the other", shared.sharedLayers > 1 && single.sharedLayers == 0,
			'${shared.sharedLayers} of ${shared.layerRecords}, ${single.sharedLayers}');
		dispose();
		tree.dispose();
		Sys.println('$checks checks: ALL PASSED');
	}
}
