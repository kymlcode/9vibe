// Rasterizes each agent SVG into a crisp, hard-edged pixel-art sprite (NearestFilter, zero anti-aliasing blur).
// Monochrome marks (currentColor) take the theme's ink colour; coloured marks keep their own quantized colours.
import * as THREE from "three";

const SPRITE_PX = 24;

export async function makeLogoTextures(agents, ink) {
  return Promise.all(agents.map(async (agent) => {
    const image = await svgImage(agent.svg, ink, SPRITE_PX * 4);
    // Downsample onto a 24x24 pixel-art grid (matches SVG viewBox 1:1 so pixel logos like Claude Code stay crisp).
    const canvas = document.createElement("canvas");
    canvas.width = SPRITE_PX;
    canvas.height = SPRITE_PX;
    const g = canvas.getContext("2d", { willReadFrequently: true });
    g.imageSmoothingEnabled = true;
    g.imageSmoothingQuality = "high";
    g.drawImage(image, 0, 0, SPRITE_PX, SPRITE_PX);

    const img = g.getImageData(0, 0, SPRITE_PX, SPRITE_PX);
    const d = img.data;
    for (let i = 0; i < d.length; i += 4) {
      const a = d[i + 3];
      if (a < 88) {
        d[i] = 0;
        d[i + 1] = 0;
        d[i + 2] = 0;
        d[i + 3] = 0;
      } else {
        const boost = 255 / Math.max(a, 140);
        d[i] = Math.min(255, Math.round(d[i] * boost));
        d[i + 1] = Math.min(255, Math.round(d[i + 1] * boost));
        d[i + 2] = Math.min(255, Math.round(d[i + 2] * boost));
        d[i + 3] = 255;
      }
    }
    g.putImageData(img, 0, 0);

    const texture = new THREE.CanvasTexture(canvas);
    texture.colorSpace = THREE.NoColorSpace;
    texture.magFilter = THREE.NearestFilter;
    texture.minFilter = THREE.NearestFilter;
    texture.generateMipmaps = false;
    texture.needsUpdate = true;
    return texture;
  }));
}

function svgImage(svg, color, size) {
  const source = svg
    .replace(/currentColor/g, color)
    .replace(/\swidth="1em"/, ` width="${size}"`)
    .replace(/\sheight="1em"/, ` height="${size}"`);
  const image = new Image();
  image.src = "data:image/svg+xml;charset=utf-8," + encodeURIComponent(source);
  return image.decode().then(() => image);
}
