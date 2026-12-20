#!/usr/bin/env python3

import argparse

from ftplib import FTP
from os import stat

parser = argparse.ArgumentParser(description='Tool to boot AVM EVA ramdisk images.')
parser.add_argument('ip', type=str, help='IP-address to transfer the image to')
parser.add_argument('image', type=str, help='Location of the ramdisk image')
parser.add_argument('--offset', type=lambda x: int(x,0), help='Offset to load the image to in hex format with leading 0x. Only needed for non-lantiq devices.')
parser.add_argument('--ram-base', type=lambda x: int(x,0), default=0x80000000, help='Start address of the RAM (default: 0x80000000, lantiq)')
parser.add_argument('--ram-size', type=lambda x: int(x,0), default=0x8000000, help='Size of the RAM; the image goes to its end (default: 0x8000000)')
args = parser.parse_args()

size = stat(args.image).st_size
# arbitrary size limit, to prevent the address calculations from overflows etc.
assert size < 0x2000000

if args.offset:
	addr = size
	haddr = args.offset
else:
	# We need to align the address.
	# A page boundary seems to be sufficient on 7362sl and 7412
	addr = ((args.ram_size - size) & ~0xfff)
	haddr = args.ram_base + addr

ram_end = args.ram_base + args.ram_size

img = open(args.image, "rb")
ftp = FTP(args.ip, 'adam2', 'adam2')

def adam(cmd):
	print("> %s"%(cmd))
	resp = ftp.sendcmd(cmd)
	print("< %s"%(resp))
	assert resp[0:3] == "200"

ftp.set_pasv(True)
# The following parameters allow booting the avm recovery system with this
# script.
adam('SETENV memsize 0x%08x'%(addr))
adam('SETENV kernel_args_tmp mtdram1=0x%08x,0x%08x'%(haddr, ram_end))
adam('MEDIA SDRAM')
ftp.storbinary('STOR 0x%08x 0x%08x'%(haddr, ram_end), img)
img.close()
ftp.close()
