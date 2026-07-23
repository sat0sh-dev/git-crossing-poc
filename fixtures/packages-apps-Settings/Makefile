CXX ?= g++
AR ?= ar
CXXFLAGS ?= -std=c++17 -Wall -Wextra -Werror -O2

BUILD_DIR := build
LIBRARY := $(BUILD_DIR)/libsettings.a
OBJECT := $(BUILD_DIR)/normalize.o
TEST := $(BUILD_DIR)/settings_test

.PHONY: all test clean

all: $(LIBRARY)

$(BUILD_DIR):
	mkdir -p $@

$(OBJECT): src/normalize.cpp include/settings/normalize.h | $(BUILD_DIR)
	$(CXX) $(CXXFLAGS) -Iinclude -c $< -o $@

$(LIBRARY): $(OBJECT)
	$(AR) rcs $@ $^

$(TEST): tests/normalize_test.cpp $(LIBRARY)
	$(CXX) $(CXXFLAGS) -Iinclude $< $(LIBRARY) -o $@

test: $(TEST)
	./$(TEST)

clean:
	rm -rf $(BUILD_DIR)
