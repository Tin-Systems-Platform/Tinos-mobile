.section .rodata.limine_base_revision,"a",%progbits
.balign 8
.global limine_base_revision
.type limine_base_revision, %object
limine_base_revision:
    .quad 0xf9562b2d5c95a6c8
    .quad 0x6a7b384944536bdc
    .quad 6
.size limine_base_revision, . - limine_base_revision
