| Texture spike: level data from gen_tex.py (disc_tests/flight_tex/out).
        .section .rodata
        .even
        .globl  lvl_boxes, lvl_quads, lvl_verts, lvl_path
lvl_boxes: .incbin "boxes.bin"
        .even
lvl_quads: .incbin "quads.bin"
        .even
lvl_verts: .incbin "verts.bin"
        .even
lvl_path:  .incbin "path.bin"
        .even
