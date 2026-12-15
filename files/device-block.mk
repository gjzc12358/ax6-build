
define Device/redmi_ax6-stock
	$(call Device/redmi_ax6)
	DEVICE_VARIANT := (stock layout)
	KERNEL_SIZE :=
	ARTIFACTS :=
endef
TARGET_DEVICES += redmi_ax6-stock
