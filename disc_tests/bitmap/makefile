# Bitmap transfer test disc (Megadev). Build with disc_tests/bitmap/build.sh.
PROJECT_ID:=bmtest
TARGET:=MEGACD
PROJECT_NAME:="ASCENT BITMAP TEST"
HEADER_SOFTWARE_ID="GM 00-0000-00"
REGION?=EU
VIDEO?=PAL
SRC_PATH:=src
RES_PATH:=res
BUILD_PATH:=build
DISC_PATH:=disc_root
CC_FLAGS?=-O2 -fomit-frame-pointer
AS_FLAGS:=$(if $(BORDER),-DBORDER=1) $(if $(NORENDER),-DNORENDER=1)
LD_FLAGS:=--defsym=SP_LENGTH=0x6000
MEGADEV_PATH?=$(HOME)/src/megadev

$(shell mkdir -p $(RES_PATH) $(BUILD_PATH) $(DISC_PATH))

include $(MEGADEV_PATH)/megadev.make

.PHONY: all clean
all: $(PROJECT_ID).iso

clean:
	@rm -rf $(PROJECT_ID).iso $(BUILD_PATH) $(DISC_PATH)
