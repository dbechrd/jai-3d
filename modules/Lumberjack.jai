// MIT License:
//
// Copyright (c) 2026 Dan Bechard
// 
// Permission is hereby granted, free of charge, to any person obtaining a copy
// of this software and associated documentation files (the "Software"), to deal
// in the Software without restriction, including without limitation the rights
// to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
// copies of the Software, and to permit persons to whom the Software is
// furnished to do so, subject to the following conditions:
// 
// The above copyright notice and this permission notice shall be included in all
// copies or substantial portions of the Software.
// 
// THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
// IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
// FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
// AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
// LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
// OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
// SOFTWARE.

#module_parameters ()(
    LOG_THREAD_INDEX := false,            // print the thread index in every message
    LOG_MESSAGE_SOURCES := true,          // print filenames or inferred sources in the log file for each line
    INFER_SHORT_MODULE_NAMES := true,     // do some magic to figure out which module a log line came from (if LOG_THE_SOURCE=true)
    SET_LUMBERJACK_PRINT_STYLES := true,  // lumberjack stomps print styles in the global context. you can disable this, or you can override the styles again after calling lumberjack_init().
    WIN32_MSGBOX_ON_ERROR := false,       // If Windows, show msgbox on ERROR logs.
    WIN32_MSGBOX_MESSAGE_LIMIT := 3       // Maximum number of errors to pop-up in a dialog before redirecting the user to the log file.
);

Lumberjack_State :: struct {
    log_source: string;  // [optional] user-provided description of where the log entry came from
}

#add_context lumberjack: Lumberjack_State;

// Call this once at the start of your program. Opens the log file handle and sets up the context.
lumberjack_init :: (filepath: string, log_level := Log_Level.VERY_VERBOSE) -> success: bool {
    assert(xx filepath, "Lumberjack expected a valid filepath.");
    if !filepath return false;

    assert(!is_valid(log_file), "Lumberjack already initialized.");
    if is_valid(log_file) return false;

    file, success := file_open(filepath, for_writing=true, keep_existing_content=false);
    if !success {
        log_error("Failed to open lumberjack log file path: %", filepath);
        return false;
    }
    log_file = file;
    context.log_level = log_level;
    lumberjack_remap_context();
    return true;
}

// Used by init, but can also be called manually when setting up a new context in a #c_call callback.
lumberjack_remap_context :: (log_source: string = "") -> success: bool {
    if !is_valid(log_file) return false;

    context.logger = lumberjack_logger;
    context.lumberjack.log_source = log_source;
    #if SET_LUMBERJACK_PRINT_STYLES {
        lumberjack_set_context_print_styles();
    }
    return true;
}

// Call this once at the end of your program (highly encouraged, to ensure log file is flushed to disk).
lumberjack_deinit :: () {
    file_close(*log_file);
    context.logger = runtime_support_default_logger;
    context.lumberjack = .{};
}

// This can be used on its own without the logger if you just like the print styles (e.g. for printing to console)
lumberjack_set_context_print_styles :: () {
    context.print_style.default_format_struct.use_long_form_if_more_than_this_many_members = -1;
    context.print_style.default_format_struct.use_newlines_if_long_form = true;
    context.print_style.default_format_array.stop_printing_after_this_many_elements = 1000;
    context.print_style.default_format_float.trailing_width = 3;
    context.print_style.default_format_float.zero_removal = .NO;
}

// This can used on its own without the file logger if you want to print messages to console, or your fancy in-game chat window, or whatever.
lumberjack_build_log_message :: (message: string, data: *void, info: Log_Info) -> string {
    builder: String_Builder;

    // timestamp
    timestamp := seconds_since_init();
    print_to_builder(*builder, "[%s]", timestamp);

    // thread inex
    #if LOG_THREAD_INDEX {
        print_to_builder(*builder, "[%]", context.thread_index);
    }

    // message source
    #if LOG_MESSAGE_SOURCES {
        if info.location.line_number {
            before := builder_string_length(*builder);
            pad_right := 0;

            append(*builder, "[ ");

            if context.lumberjack.log_source {
                print_to_builder(*builder, "%", context.lumberjack.log_source);
                pad_right = 16;
            } else {
                #if INFER_SHORT_MODULE_NAMES {
                    // try to extract the module name, rather than just printing fully qualified file paths (YMMV)
                    log_source := info.location.fully_pathed_filename;
                    module_split := split(log_source, "modules/",, temp);
                    if module_split.count > 1 {
                        log_source = split(module_split[module_split.count-1], "/",, temp)[0];
                        print_to_builder(*builder, "%", log_source);
                    }
                    pad_right = 16;
                } else {
                    print_to_builder(*builder, "%:%", info.location.fully_pathed_filename, info.location.line_number);
                    pad_right = 80;
                }
            }

            if pad_right {
                bytes := builder_string_length(*builder) - before;
                if bytes < pad_right {
                    for 0..pad_right-bytes-1 {
                        append(*builder, " ");
                    }
                }
            }
            append(*builder, " ]");
        }
    }

    // log level
    if info.common_flags & .ERROR {
        append(*builder, "[ Error   ] ");
    } else if info.common_flags & .WARNING {
        append(*builder, "[ Warning ] ");
    } else {
        append(*builder, "[         ] ");
    }

    // message
    append(*builder, message);
    if message[message.count-1] != #char "\n" {
        append(*builder, "\n");
    }

    output := builder_to_string(*builder,, temp);
    return output;
};

// The actual Jai "Logger" proc. Kept simple intentionally, most functionality is available without this.
lumberjack_logger :: (message: string, data: *void, info: Log_Info) {
    if !message then return;
    if info.common_flags & .VERY_VERBOSE_ONLY && context.log_level < .VERY_VERBOSE then return;
    if info.common_flags & .VERBOSE_ONLY && context.log_level < .VERBOSE then return;

    log_msg := lumberjack_build_log_message(message, data, info);

    #if WIN32_MSGBOX_ON_ERROR && OS == .WINDOWS {
        if info.common_flags & .ERROR && msgbox_shown_count < WIN32_MSGBOX_MESSAGE_LIMIT {
            #import "Windows";
            #import "File";
            msgbox_shown_count += 1;
            MessageBoxA(null, log_msg.data, tprint("Error %", msgbox_shown_count).data, MB_ICONSTOP);
            if msgbox_shown_count == WIN32_MSGBOX_MESSAGE_LIMIT {
                details := ifx is_valid(log_file)
                    then tprint("See log file for more details:\n%", file_get_canonical_path(log_file))
                    else "See stdout/stderr for more info.";
                MessageBoxA(null, details.data, "Error Limit Exceeded", MB_ICONEXCLAMATION);
            }
        }
    }

    if is_valid(log_file) {
        one_time_init(*mutex_initted, init_mutex());
        lock(*mutex);
        file_write(*log_file, log_msg);
        unlock(*mutex);
    } else {
        runtime_support_default_logger(log_msg, data, info);
    }
};

// It makes me sad that Basic doesn't offer this. So here you go.
log_warning :: (format_string: string, args: ..Any, loc := #caller_location, flags := Log_Flags.NONE, user_flags : u32 = 0, section : *Log_Section = null) {
    new_flags := flags | .WARNING;
    log(format_string, ..args, loc, new_flags, user_flags, section);
} @PrintLike

#scope_file

mutex_initted: s32 = 0;
mutex: Mutex;  // mutex for log writes
log_file: File;
#if WIN32_MSGBOX_ON_ERROR && OS == .WINDOWS {
    msgbox_shown_count := 0;  // to prevent infinite msg boxes
}

init_mutex :: () {
    init(*mutex, "lumberjack_mutex");
}

#import "Basic";
#import "String";
#import "File";
#import "Thread";