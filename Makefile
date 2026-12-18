TARGET := iphone:clang:latest:15.0
INSTALL_TARGET_PROCESSES = SpringBoard Preferences
ARCHS = arm64 arm64e

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = DePuke

DePuke_FILES = $(wildcard *.x) $(wildcard *.m)
DePuke_CFLAGS = -fobjc-arc -I. -Wall
# make DEPUKE_DEBUG=1 (or build.sh debug): synthetic drive and log to /var/mobile/Library/Caches/DePuke.log
ifeq ($(DEPUKE_DEBUG),1)
DePuke_CFLAGS += -DDEPUKE_DEBUG=1
endif
DePuke_FRAMEWORKS = UIKit CoreGraphics CoreMotion QuartzCore CoreLocation

include $(THEOS_MAKE_PATH)/tweak.mk

SUBPROJECTS += prefs cc
include $(THEOS_MAKE_PATH)/aggregate.mk
