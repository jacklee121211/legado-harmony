# -*- coding: utf-8 -*-
"""
生成「媒体测试书」（epub3），专供 `MediaIndex` / `ReaderMediaViewer` 真机验证。
================================================================================
为什么单独写一个脚本：
  `gen_books.py` 只覆盖 txt/epub/mobi/azw/azw3 的**格式解析**验证，里面没有任何
  媒体资源。而媒体链路（扫描 → 面板 → 播放器）需要真实的 gif/mp3/mp4 文件，
  且要覆盖多种 HTML 写法（<img>/<audio>/<video>/<a href>）。

本书结构（每章只放一种元素，便于"翻到第 N 章就该出现第 N 种媒体"）：
  T1  <audio src>      单音频
  T2  <video src>      单视频
  T3  <img src> 动图    单 gif
  T4  <a href="*.mp4">  链接形态（2026-11-26 新增识别）
  T5  <audio> + <video> 同章双媒体
  T6  正文夹媒体        内联混排

媒体文件（全部**程序生成**，不依赖外部素材）：
  · qwq.mp3 —— 用最小合法 MP3 帧头拼出的静音流（可被 AVPlayer 解码）
  · clip.mp4 —— 用 ffmpeg 若可用则生成；否则写一个占位并明确标注
  · anim.gif —— 用纯 Python 手写 GIF89a（多帧），可被 Image 循环播放

用法：python gen_media_book.py
输出：out/media-probe.epub
"""

import os
import struct
import zipfile
import uuid

OUT_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'out')
OUT_NAME = 'media-probe.epub'

BOOK_TITLE = '媒体测试书'
BOOK_AUTHOR = '喵阅测试'
BOOK_UID = 'urn:uuid:' + str(uuid.uuid5(uuid.NAMESPACE_URL, 'miaoyue-media-probe'))


# ── 1. 生成多帧 GIF89a（3 帧纯色循环）──────────────────────────────────────
def make_gif() -> bytes:
    """
    多帧 GIF：**优先用 ffmpeg**，没有 ffmpeg 才回落手写单帧。

    ⚠️ 2026-11-26 教训（真机实测）：手写那版**只出 1 帧** —— `ffprobe` 实测
    `nb_frames=1`，真机 ArkUI `Image` 直接显示**全黑**。根因是 LZW 位流编码错
    （清表码/码长切换/块终止都没写对）。GIF 带压缩算法，不要手搓。
    ⇒ 真机验证"动图会不会动"必须用**确实多帧**的样本，否则测的是假象。
    """
    import shutil
    import subprocess
    ff = shutil.which('ffmpeg')
    if ff:
        tmp = os.path.join(OUT_DIR, '_tmp_anim.gif')
        try:
            # 三段纯色拼接 → palettegen/paletteuse 出合法 GIF；-loop 0 = 无限循环
            subprocess.run([
                ff, '-y', '-loglevel', 'error',
                '-f', 'lavfi', '-i', 'color=c=red:s=80x80:d=0.4',
                '-f', 'lavfi', '-i', 'color=c=green:s=80x80:d=0.4',
                '-f', 'lavfi', '-i', 'color=c=blue:s=80x80:d=0.4',
                '-filter_complex',
                '[0:v][1:v][2:v]concat=n=3:v=1:a=0,split[a][b];[a]palettegen[p];[b][p]paletteuse',
                '-loop', '0', tmp
            ], check=True, capture_output=True)
            with open(tmp, 'rb') as f:
                data = f.read()
            os.remove(tmp)
            print(f'  [gif] ffmpeg 生成成功，{len(data)} 字节')
            return data
        except Exception as e:
            print(f'  [gif] ffmpeg 失败：{e}，回落手写单帧')
    print('  [gif] 未找到 ffmpeg ⇒ 手写单帧兜底（真机可能全黑）')
    return _make_gif_manual()


def _make_gif_manual() -> bytes:
    """
    ⚠️ 兜底实现，**已知只出 1 帧**（2026-11-26 实测 ffprobe nb_frames=1、真机全黑）。
    保留只为"没装 ffmpeg 时至少有个文件"，**不要用它验证动画**。
    """
    w, h = 40, 40
    out = bytearray()
    out += b'GIF89a'
    # Logical Screen Descriptor：宽高 + 无全局色表标志 + 背景色 + 像素比
    out += struct.pack('<HH', w, h) + bytes([0x00, 0x00, 0x00])
    # Netscape 循环扩展（无限循环）
    out += b'\x21\xFF\x0BNETSCAPE2.0\x03\x01\x00\x00\x00'

    colors = [(220, 40, 40), (40, 160, 60), (40, 80, 200)]
    for c in colors:
        # Graphic Control Extension：帧延迟 20 (1/100s)，不透明
        out += b'\x21\xF9\x04\x00\x14\x00\x00\x00'
        # Image Descriptor：局部色表 2 色
        out += b'\x2C' + struct.pack('<HHHH', 0, 0, w, h) + bytes([0x81])
        # 局部色表（2 色）：目标色 + 黑
        out += bytes(c) + bytes([0, 0, 0])
        # LZW 最小码长 2；用"清表码 + 像素字面量"方式
        # 简化：整幅用单色 ⇒ 编码成 清表(4) + 像素0 重复 + 结束(5)
        # 为最大兼容，这里直接给一串像素值 0（index 0 = 目标色）
        min_code = 2
        clear = 1 << min_code
        end = clear + 1
        codes = [clear]
        codes += [0] * (w * h)
        codes.append(end)
        # 打包成 LZW 位流（每码 3 bit，因为 min_code=2 ⇒ 3 bit）
        bits = 3
        acc = 0
        nbit = 0
        data = bytearray()
        for code in codes:
            acc |= code << nbit
            nbit += bits
            while nbit >= 8:
                data.append(acc & 0xFF)
                acc >>= 8
                nbit -= 8
        if nbit > 0:
            data.append(acc & 0xFF)
        # 分块输出（每块最多 255 字节）
        out.append(min_code)
        i = 0
        while i < len(data):
            chunk = data[i:i + 255]
            out.append(len(chunk))
            out += chunk
            i += 255
        out.append(0)  # 块结束
    out += b'\x3B'  # Trailer
    return bytes(out)


# ── 2. 生成最小可解码 MP3（静音，约 2 秒）─────────────────────────────────────
def make_mp3() -> bytes:
    """
    最小 MP3：MPEG-1 Layer III，44.1kHz，单声道，128kbps。
    每帧 417 字节；写 40 帧 ≈ 1 秒多。
    帧内容全 0（静音），帧头合法 ⇒ AVPlayer 能识别 duration 并播放。
    """
    frame = bytearray()
    # 帧头 4 字节：FF FB 90 00（MPEG1 Layer3, 128kbps, 44100Hz, 无填充）
    frame += b'\xFF\xFB\x90\x00'
    frame += b'\x00' * (417 - 4)
    return bytes(frame) * 40


# ── 3. 生成最小可解码 MP4（纯 Python 手写 ftyp+moov+mdat 太复杂）──────────────
def make_mp4() -> bytes:
    """
    优先用 ffmpeg 生成真实可播放的 mp4；没有 ffmpeg 时给一个**明确标注的占位**。

    ⚠️ 占位不是合法 mp4：真机上 `Video` 会报 `onError`，这本身也是有效验证点
      （至少能确认"打不开时不会崩"）。要测真播放必须有 ffmpeg。
    """
    import shutil
    import subprocess
    ff = shutil.which('ffmpeg')
    if ff:
        tmp = os.path.join(OUT_DIR, '_tmp_clip.mp4')
        try:
            # ⚠️ 时长 3s → 15s（2026-11-26）：3 秒的片子自动播放瞬间就结束，
            #   没法验证"倍速重建后是否从原位置续播"（播完再改倍速，续播无从观察）。
            #   15 秒足够先 seek 到中段、再切倍速、再回读位置。
            subprocess.run([ff, '-y', '-f', 'lavfi', '-i',
                            'testsrc=size=320x240:rate=15:duration=15',
                            '-pix_fmt', 'yuv420p', tmp],
                           check=True, capture_output=True)
            with open(tmp, 'rb') as f:
                data = f.read()
            os.remove(tmp)
            print(f'  [mp4] ffmpeg 生成成功，{len(data)} 字节')
            return data
        except Exception as e:
            print(f'  [mp4] ffmpeg 失败：{e}，改用占位')
    print('  [mp4] 未找到 ffmpeg ⇒ 写占位（真机会 onError，属预期）')
    return b'\x00\x00\x00\x18ftypisom' + b'\x00' * 64


# ── 4. 各章 HTML ──────────────────────────────────────────────────────────────
def chapter_html(title: str, body: str) -> str:
    return f'''<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>{title}</title></head>
<body>
<h1>{title}</h1>
{body}
</body>
</html>'''


CHAPTERS = [
    ('T1 音频',
     '<p>本章只有一段音频：</p>\n<audio src="../Audio/qwq.mp3" controls="controls">音频</audio>'),
    ('T2 视频',
     '<p>本章只有一段视频：</p>\n<video src="../Video/clip.mp4" controls="controls">视频</video>'),
    ('T3 动图',
     '<p>本章只有一张动图：</p>\n<p><img src="../Images/anim.gif" alt="动图"/></p>'),
    ('T4 链接形态',
     '<p>本章媒体是**链接**形态（2026-11-26 新增识别）：</p>\n'
     '<p><a href="../Video/clip.mp4">点这里打开 clip.mp4</a></p>\n'
     '<p><a href="../Audio/qwq.mp3">点这里打开 qwq.mp3</a></p>'),
    ('T5 双媒体',
     '<p>本章同时有音频和视频：</p>\n'
     '<audio src="../Audio/qwq.mp3" controls="controls">音频</audio>\n'
     '<video src="../Video/clip.mp4" controls="controls">视频</video>'),
    ('T6 内联混排',
     '<p>媒体夹在正文中间：</p>\n'
     '<p><img src="../Images/anim.gif" alt="动图"/></p>\n'
     '<p>上面是动图，下面还有音频：</p>\n'
     '<audio src="../Audio/qwq.mp3" controls="controls">音频</audio>'),
]


def build():
    os.makedirs(OUT_DIR, exist_ok=True)
    path = os.path.join(OUT_DIR, OUT_NAME)

    gif = make_gif()
    mp3 = make_mp3()
    mp4 = make_mp4()

    # manifest / spine / ncx
    items = []
    spine = []
    navpoints = []
    for i, (title, _) in enumerate(CHAPTERS, start=1):
        items.append(f'    <item id="ch{i}" href="Text/ch{i}.xhtml" '
                     f'media-type="application/xhtml+xml"/>')
        spine.append(f'    <itemref idref="ch{i}"/>')
        navpoints.append(
            f'    <navPoint id="np{i}" playOrder="{i}">'
            f'<navLabel><text>{title}</text></navLabel>'
            f'<content src="Text/ch{i}.xhtml"/></navPoint>')

    opf = f'''<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="BookId">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>{BOOK_TITLE}</dc:title>
    <dc:creator>{BOOK_AUTHOR}</dc:creator>
    <dc:identifier id="BookId">{BOOK_UID}</dc:identifier>
    <dc:language>zh-CN</dc:language>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
{chr(10).join(items)}
    <item id="gif" href="Images/anim.gif" media-type="image/gif"/>
    <item id="mp3" href="Audio/qwq.mp3" media-type="audio/mpeg"/>
    <item id="mp4" href="Video/clip.mp4" media-type="video/mp4"/>
  </manifest>
  <spine toc="ncx">
{chr(10).join(spine)}
  </spine>
</package>'''

    ncx = f'''<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <head><meta name="dtb:uid" content="{BOOK_UID}"/></head>
  <docTitle><text>{BOOK_TITLE}</text></docTitle>
  <navMap>
{chr(10).join(navpoints)}
  </navMap>
</ncx>'''

    container = '''<?xml version="1.0" encoding="utf-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>'''

    with zipfile.ZipFile(path, 'w', zipfile.ZIP_DEFLATED) as z:
        # mimetype 必须第一个且不压缩（epub 规范）
        z.writestr(zipfile.ZipInfo('mimetype'), 'application/epub+zip',
                   compress_type=zipfile.ZIP_STORED)
        z.writestr('META-INF/container.xml', container)
        z.writestr('OEBPS/content.opf', opf)
        z.writestr('OEBPS/toc.ncx', ncx)
        for i, (title, body) in enumerate(CHAPTERS, start=1):
            z.writestr(f'OEBPS/Text/ch{i}.xhtml', chapter_html(title, body))
        z.writestr('OEBPS/Images/anim.gif', gif)
        z.writestr('OEBPS/Audio/qwq.mp3', mp3)
        z.writestr('OEBPS/Video/clip.mp4', mp4)

    size = os.path.getsize(path)
    # ⚠️ 不要用 emoji：中文 Windows 控制台是 GBK，`✅` 会抛 UnicodeEncodeError
    #   （虽然文件已写完，但脚本以非零码退出，容易被误判成"生成失败"）
    print(f'\n[OK] 生成完成：{path}  ({size} 字节)')
    print(f'   章节 {len(CHAPTERS)} 章，gif {len(gif)}B / mp3 {len(mp3)}B / mp4 {len(mp4)}B')
    print('   预期：翻到第 N 章，顶栏应出现媒体图标，面板里应看到对应条目')


if __name__ == '__main__':
    build()
