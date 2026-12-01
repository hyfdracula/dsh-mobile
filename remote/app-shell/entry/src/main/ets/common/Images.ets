/**
 * Pick images from the system gallery and turn them into the base64 payload the
 * dsh-mobile `/images` route expects.
 *
 * The photo picker is a system UI: it grants read access to exactly the files
 * the user taps, so no media permission is declared in `module.json5`.
 */

import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { util } from '@kit.ArkTS';

/** One image part, already base64-encoded, ready for `POST …/images`. */
export interface ImagePart {
  mediaType: string;
  data: string;
  name: string;
}

/** Largest single image we allow through; the server caps the batch too. */
const MAX_IMAGE_BYTES: number = 12 * 1024 * 1024;
/** Compress large camera/gallery photos above 600 KB so cellular uploads stay fast and reliable. */
const COMPRESS_TRIGGER_BYTES: number = 600 * 1024;
const COMPRESS_MAX_DIM: number = 2048;
const COMPRESS_SOFT_TARGET_BYTES: number = 1536 * 1024;

interface CompressedResult {
  bytes: Uint8Array;
  mediaType: string;
  name: string;
}

function replaceExtJpg(name: string): string {
  const dot: number = name.lastIndexOf('.');
  if (dot > 0) {
    return name.slice(0, dot) + '.jpg';
  }
  return name + '.jpg';
}

/**
 * 对超大相册/相机图片（非 GIF 且 > 600 KB）自动按长边 2048px + JPEG 质量压缩，
 * 将动辄 4~10 MB 的原图降至 ~300~800 KB，大幅缩短移动网络公网上传耗时并避免超时。
 */
async function compressIfNeeded(rawBuf: ArrayBuffer, rawLen: number, mediaType: string,
  name: string): Promise<CompressedResult> {
  const fallback: CompressedResult = {
    bytes: new Uint8Array(rawBuf, 0, rawLen),
    mediaType: mediaType,
    name: name
  };
  if (mediaType === 'image/gif' || rawLen <= COMPRESS_TRIGGER_BYTES) {
    return fallback;
  }
  let src: image.ImageSource | null = null;
  let pm: image.PixelMap | null = null;
  let packer: image.ImagePacker | null = null;
  try {
    const exactBuf: ArrayBuffer = rawLen === rawBuf.byteLength ? rawBuf : rawBuf.slice(0, rawLen);
    src = image.createImageSource(exactBuf);
    const info: image.ImageInfo = await src.getImageInfo();
    const w: number = info.size.width;
    const h: number = info.size.height;
    if (w <= 0 || h <= 0) {
      return fallback;
    }
    const maxSide: number = w > h ? w : h;
    const decOpts: image.DecodingOptions = {};
    if (maxSide > COMPRESS_MAX_DIM) {
      const scale: number = COMPRESS_MAX_DIM / maxSide;
      const targetW: number = Math.max(1, Math.round(w * scale));
      const targetH: number = Math.max(1, Math.round(h * scale));
      decOpts.desiredSize = { width: targetW, height: targetH };
    }
    pm = await src.createPixelMap(decOpts);
    packer = image.createImagePacker();
    let packed: ArrayBuffer = await packer.packToData(pm, { format: 'image/jpeg', quality: 84 });
    if (packed.byteLength > COMPRESS_SOFT_TARGET_BYTES) {
      const smaller: ArrayBuffer = await packer.packToData(pm, { format: 'image/jpeg', quality: 72 });
      if (smaller.byteLength > 0 && smaller.byteLength < packed.byteLength) {
        packed = smaller;
      }
    }
    if (packed.byteLength > 0 && packed.byteLength < rawLen) {
      return {
        bytes: new Uint8Array(packed),
        mediaType: 'image/jpeg',
        name: replaceExtJpg(name)
      };
    }
    return fallback;
  } catch (_e) {
    return fallback;
  } finally {
    if (packer !== null) {
      try {
        await packer.release();
      } catch (_e1) {}
    }
    if (pm !== null) {
      try {
        await pm.release();
      } catch (_e2) {}
    }
    if (src !== null) {
      try {
        await src.release();
      } catch (_e3) {}
    }
  }
}

/** Map a file extension onto one of the media types the server accepts. */
function mediaTypeOf(uri: string): string {
  const lower: string = uri.toLowerCase();
  if (lower.endsWith('.png')) {
    return 'image/png';
  }
  if (lower.endsWith('.webp')) {
    return 'image/webp';
  }
  if (lower.endsWith('.gif')) {
    return 'image/gif';
  }
  return 'image/jpeg';
}

/** Last path segment, used only as a display name. */
function nameOf(uri: string): string {
  const cut: number = uri.lastIndexOf('/');
  let tail: string = cut >= 0 ? uri.slice(cut + 1) : uri;
  try {
    tail = decodeURIComponent(tail);
  } catch (e) {
  }
  return tail.length > 80 ? tail.slice(tail.length - 80) : tail;
}

/** Read one picked uri into an `ImagePart`; `undefined` when it is too large. */
async function readOne(uri: string): Promise<ImagePart | undefined> {
  const file: fileIo.File = await fileIo.open(uri, fileIo.OpenMode.READ_ONLY);
  try {
    const st: fileIo.Stat = await fileIo.stat(file.fd);
    if (st.size <= 0 || st.size > MAX_IMAGE_BYTES) {
      return undefined;
    }
    const buf: ArrayBuffer = new ArrayBuffer(st.size);
    let offset: number = 0;
    while (offset < st.size) {
      const n: number = await fileIo.read(file.fd, buf, { offset: offset, length: st.size - offset });
      if (n <= 0) {
        break;
      }
      offset += n;
    }
    if (offset <= 0) {
      return undefined;
    }
    const rawType: string = mediaTypeOf(uri);
    const rawName: string = nameOf(uri);
    const res: CompressedResult = await compressIfNeeded(buf, offset, rawType, rawName);
    const data: string = new util.Base64Helper().encodeToStringSync(res.bytes);
    return { mediaType: res.mediaType, data: data, name: res.name };
  } finally {
    try {
      await fileIo.close(file);
    } catch (e) {
    }
  }
}

/**
 * Open the gallery picker and return the chosen images.
 * @returns the encoded parts; an empty array when the user cancels.
 */
export async function pickImages(limit: number): Promise<ImagePart[]> {
  const picker: photoAccessHelper.PhotoViewPicker = new photoAccessHelper.PhotoViewPicker();
  const opt: photoAccessHelper.PhotoSelectOptions = new photoAccessHelper.PhotoSelectOptions();
  opt.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
  opt.maxSelectNumber = limit;
  const picked: photoAccessHelper.PhotoSelectResult = await picker.select(opt);
  const out: ImagePart[] = [];
  for (const uri of picked.photoUris) {
    const part = await readOne(uri);
    if (part !== undefined) {
      out.push(part);
    }
  }
  return out;
}

/** Turn already-granted uris (e.g. from the camera picker) into image parts. */
export async function fromUris(uris: string[]): Promise<ImagePart[]> {
  const out: ImagePart[] = [];
  for (const uri of uris) {
    const part = await readOne(uri);
    if (part !== undefined) {
      out.push(part);
    }
  }
  return out;
}
