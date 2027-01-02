ASSERT(_iram_end <= 0x40840000, "code reaches into the sample memory")
ASSERT(_bss_end <= 0x40840000, "variables reach into the sample memory")
