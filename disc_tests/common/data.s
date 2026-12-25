| Flight spikes: level and table data from gen_flight.py (disc_tests/common/build).
        .section .rodata
        .even
        .globl  lvl_boxes, lvl_quads, lvl_verts, lvl_thr, lvl_path
lvl_boxes: .incbin "boxes.bin"
        .even
lvl_quads: .incbin "quads.bin"
        .even
lvl_verts: .incbin "verts.bin"
        .even
lvl_thr:   .incbin "thr.bin"
        .even
lvl_path:  .incbin "path.bin"
        .even
#ifdef TILES
        .globl  lvl_lut, lvl_masks
lvl_lut:   .incbin "lut.bin"
        .even
lvl_masks: .incbin "masks.bin"
        .even
#endif
