CXX ?= g++
AR ?= ar
CXXFLAGS ?= -std=c++17 -Wall -Wextra -Werror -O2

BUILD_DIR := build
LIBRARY := $(BUILD_DIR)/libvendor_demo.a
OBJECT := $(BUILD_DIR)/product.o
TEST := $(BUILD_DIR)/vendor_demo_test

.PHONY: all test clean

all: $(LIBRARY)

$(BUILD_DIR):
	mkdir -p $@

$(OBJECT): src/product.cpp include/vendor_demo/product.h | $(BUILD_DIR)
	$(CXX) $(CXXFLAGS) -Iinclude -c $< -o $@

$(LIBRARY): $(OBJECT)
	$(AR) rcs $@ $^

$(TEST): tests/product_test.cpp $(LIBRARY)
	$(CXX) $(CXXFLAGS) -Iinclude $< $(LIBRARY) -o $@

test: $(TEST)
	./$(TEST)

clean:
	rm -rf $(BUILD_DIR)
