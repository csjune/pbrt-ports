#pragma once
// Minimal dirent stub (file.cpp uses sys_list_dir directly)
struct dirent { char d_name[256]; unsigned char d_type; };
typedef struct V4zDir DIR;
