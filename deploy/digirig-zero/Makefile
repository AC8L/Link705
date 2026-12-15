# ES8328/ES8388 codec driver (mainline sound/soc/codecs), built out of tree because the RPi kernel leaves it off
obj-m := snd-soc-es8328.o snd-soc-es8328-i2c.o
snd-soc-es8328-y := es8328.o
snd-soc-es8328-i2c-y := es8328-i2c.o

KVER ?= $(shell uname -r)
KDIR ?= /lib/modules/$(KVER)/build

all:
	$(MAKE) -C $(KDIR) M=$(CURDIR) modules

clean:
	$(MAKE) -C $(KDIR) M=$(CURDIR) clean
