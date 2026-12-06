ARCHS = arm64 arm64e
TARGET := iphone:clang:latest:14.0
INSTALL_TARGET_PROCESSES = QQ

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = QQFarm

QQFarm_FILES = Tweak.x \
               src/hooks/QQFarmWebSocket.x \
               src/hooks/QQFarmNetworkTap.x \
               src/hooks/QQFarmSummonGesture.x \
               src/utils/QQFarmUtils.m \
               src/utils/QQFarmDiag.m \
               src/utils/QQFarmProtobuf.m \
               src/utils/QQFarmFriendCapture.m \
               src/ui/QQFarmOverlay.mm

QQFarm_CFLAGS = -fobjc-arc

include $(THEOS_MAKE_PATH)/tweak.mk
