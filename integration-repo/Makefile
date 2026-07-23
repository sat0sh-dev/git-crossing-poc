CXX ?= g++
CXXFLAGS ?= -std=c++17 -Wall -Wextra -Werror -O2

BUILD_DIR := build
COMPONENT_ROOT ?= components
PLATFORM := $(COMPONENT_ROOT)/platform-frameworks-base
SETTINGS := $(COMPONENT_ROOT)/packages-apps-Settings
VENDOR := $(COMPONENT_ROOT)/vendor-nml-demo
TEST := $(BUILD_DIR)/integration_test

.PHONY: all components test clean

all: $(TEST)

components:
	$(MAKE) -C $(PLATFORM) all
	$(MAKE) -C $(SETTINGS) all
	$(MAKE) -C $(VENDOR) all

$(BUILD_DIR):
	mkdir -p $@

$(TEST): components src/status.cpp tests/status_test.cpp include/integration/status.h | $(BUILD_DIR)
	$(CXX) $(CXXFLAGS) \
	  -Iinclude -I$(PLATFORM)/include -I$(SETTINGS)/include -I$(VENDOR)/include \
	  src/status.cpp tests/status_test.cpp \
	  $(PLATFORM)/build/libplatform_base.a \
	  $(SETTINGS)/build/libsettings.a \
	  $(VENDOR)/build/libvendor_demo.a \
	  -o $@

test: $(TEST)
	./$(TEST)

clean:
	rm -rf $(BUILD_DIR)
	$(MAKE) -C $(PLATFORM) clean
	$(MAKE) -C $(SETTINGS) clean
	$(MAKE) -C $(VENDOR) clean
