SRC_MAIN    :: "src/main.jai";      // main file to build
EXE_NAME    :: "3d";                // required
ICO_FILE    :: ""; //icon.ico";          // set to "" to disable
IMPORT_DIR  :: "../jai-modules";    // this should probably be an array heh

IS_JAILS        :: #exists(JAILS_DIAGNOSTICS_BUILD);
IPROF           :: false;               // enable on-screen performance profiler
PERF_REPORT     :: !IS_JAILS && false;  // print perf report in build output
CODEX           :: !IS_JAILS && false;  // generate a Codex program complexity export
VERBOSE         :: !IS_JAILS && false;  // log debug info during build (apparently options.verbose is not a thing that works, mailed this)
COMPILE_SHADERS :: !IS_JAILS && true;   // compile slang shaders
DISASM_SHADERS  :: !IS_JAILS && false;   // output Spir-V disassembly for shaders

#run,stallable build();

build :: () {
    context.print_style.default_format_struct.use_long_form_if_more_than_this_many_members = -1;
    context.print_style.default_format_struct.use_newlines_if_long_form = true;

    #if COMPILE_SHADERS {
        log("Compiling shaders...");
        #import "Process";
        working_directory := get_working_directory();
        shader_source_path := tprint("%/bin/assets/shaders/shader.slang", working_directory);
        shader_output_path := tprint("%/bin/assets/shaders/shader.spv", working_directory);
        shader_disasm_path := tprint("%/bin/assets/shaders/shader.spvasm", working_directory);
        slang_result, slang_output, slang_error := run_command(
            "slangc",
            shader_source_path,
            "-matrix-layout-row-major",
            "-target",
            "spirv",
            "-profile",
            "spirv_1_3",
            "-emit-spirv-directly",
            "-fvk-use-entrypoint-name",
            "-entry",
            "vertMain",
            "-entry",
            "fragMain",
            "-o",
            shader_output_path,
            working_directory=working_directory,
            capture_and_return_output=true,
        );
        if slang_output then log("stdout:\n%", slang_output);
        if slang_error  then log("stderr:\n%", slang_error);
        if slang_result.type != .EXITED || slang_result.exit_code != 0 {
            compiler_report("failed to compile shaders");
        }

        #if DISASM_SHADERS {
            log("Disassembling shaders...");
            spirv_dis_result, spirv_dis_output, spirv_dis_error := run_command(
                "spirv-dis",
                shader_output_path,
                "-o",
                shader_disasm_path,
                working_directory=working_directory,
                capture_and_return_output=true,
            );
            if spirv_dis_output then log("stdout:\n%", spirv_dis_output);
            if spirv_dis_error  then log("stderr:\n%", spirv_dis_error);
            if spirv_dis_result.type != .EXITED || spirv_dis_result.exit_code != 0 {
                compiler_report("failed to compile shaders", mode=.WARNING);
            }
        }
    }

    w := compiler_create_workspace("Target Program (via build.jai)");

    args := get_build_options(w).compile_time_command_line;
    options := get_build_options(w);
    copy_commonly_propagated_fields(get_build_options(), *options);
    options.text_output_flags &= ~.OUTPUT_LINK_LINE;

    #if VERBOSE {
        log("args: %", args);
    }

    success, plugins_to_create := parse_plugin_arguments(args);
    if !success {
        log_error("Failed to parse plugin arguments.\n");
        exit(1);
    }

    // Only Default_Metaprogram should load the Jails plugin
    for * plugins_to_create {
        if it.name == "jails_diagnostics" {
            remove it;
            break;
        }
    }

    #if VERBOSE {
        log("plugins_to_create: %", plugins_to_create);
    }

    array_add(*plugins_to_create, .{name="Check"});

    #if ICO_FILE {
        // image_to_ico("icon.png", "icon.ico");
        icon_options: [..] string;
        array_copy(*icon_options, .["-icon", ICO_FILE]);
        array_add(*plugins_to_create, .{"Icon", icon_options});
    }

    #if IPROF {
        iprof_options: [..] string;
        array_copy(*iprof_options, .[
           "-modules",
        //    "-min_size", "10"  // default is 30
        ]);
        array_add(*plugins_to_create, .{"Iprof", iprof_options});
    }

    #if PERF_REPORT {
        perf_options: [..] string;
        array_add(*plugins_to_create, .{"Performance_Report", perf_options});
    }

    #if CODEX {
        codex_options: [..] string;
        array_add(*plugins_to_create, .{"Codex", codex_options});
    }

    // Now that we know what the plugins are, init them.
    success = init_plugins(plugins_to_create, *plugins, w);
    if !success {
        log_error("A plugin init() failed. Exiting.\n");
        exit(0);
    }

    set_working_directory(#filepath);

    modules_paths: [..] string;
    array_add(*modules_paths, IMPORT_DIR);
    array_add(*modules_paths, ..options.import_path);
    options.import_path = modules_paths;
    options.output_path = "bin";
    options.output_executable_name = EXE_NAME;
    // MUST be used with LLVM back-end (i.e. MUST NOT pass '-x64'    )
    // MUST be used in release mode    (i.e. MUST     pass '-release')
    options.llvm_options.command_line = string.[
        "anything.exe",                   // your .exe name (can be any string as far as i can tell)
        // "-version",                    // display LLVM version info
        // "--help-list-hidden",          // show advanced LLVM help
        // "--pass-remarks=.*",           // dump info about all optimizations
        // "--pass-remarks-missed=.*",    // dump info about missed optimizations
        // "--pass-remarks-analysis=.*",  // honestly idk what this is.. a bunch of info about spills and alignment
        // "--debug-pass=Arguments",      // Various LLVM pass reports that work
        // "--debug-pass=Structure",      // Various LLVM pass reports that work
        // "--debug-pass=Executions",     // Various LLVM pass reports that work
        // "--debug-pass=Details",        // Various LLVM pass reports that work
        // "--print-changed",             // Print changed IRs
        // "--print-after-all",           // Print IR after every pass (this will take hours)
    ];
    // set_optimization(*options, Optimization_Type.VERY_OPTIMIZED);

    set_build_options(options, w);

    set_build_options_dc(.{do_output=false, write_added_strings=false});
    #if VERBOSE {
        print("build_options: %\n", options);
    }

    intercept_flags: Intercept_Flags;
    for plugins if it.before_intercept it.before_intercept(it, *intercept_flags);
    compiler_begin_intercept(w, intercept_flags);

    for plugins if it.add_source it.add_source(it);

    #if IPROF {
        add_build_string("IPROF :: true;\n", w);
    } else {
        add_build_string("IPROF :: false;\n", w);
    }
    add_build_file(SRC_MAIN, w);

    message_loop(w);

    compiler_end_intercept(w);

    for plugins if it.finish   it.finish  (it);
    for plugins if it.shutdown it.shutdown(it);
}

message_loop :: (w: Workspace) {
    while true {
        message := compiler_wait_for_message();

        for plugins if it.message it.message(it, message);

        if message.kind == {
            case .COMPLETE;  break;
            case .IMPORT;
                #if VERBOSE {
                    import := cast(*Message_Import) message;
                    print("Import: '%'\n", import.module_name);
                }
            case .FILE;
                #if VERBOSE {
                    file := cast(*Message_File) message;
                    print("File: '%'\n", file.fully_pathed_filename);
                }
            // case .PHASE;
            //     phase := cast(*Message_Phase) message;
            case .TYPECHECKED;
                // tc_msg := cast(*Message_Typechecked) message;
                // for tc_node: tc_msg.all {
                //     for tc_expr: tc_node.subexpressions {
                //         if tc_expr.kind == Code_Node.kind.PROCEDURE_CALL {
                //             proc_call := cast(*Code_Procedure_Call) tc_expr;
                //             call_expr := proc_call.procedure_expression;
                //             if call_expr.kind == Code_Node.Kind.IDENT {
                //                 if proc_call.arguments_sorted.count {
                //                     proc_ident := call_expr.(*Code_Ident);
                //                     print("PROCEDURE_CALL: %(", proc_ident.name);
                //                     for arg: proc_call.arguments_sorted {
                //                         if arg.kind == Code_Node.Kind.IDENT {
                //                             arg_ident := arg.(*Code_Ident);
                //                             print("%", arg_ident.name);
                //                         } else {
                //                             print("?");
                //                         }
                //                         if it_index < proc_call.arguments_sorted.count-1 {
                //                             print(", ");
                //                         }
                //                     }
                //                     print(")\n");
                //                     break tc_node;
                //                 }
                //             } else {
                //                 log("PROCEDURE_CALL: ?");
                //             }
                //         }
                //     }
                // }
        }
    }
}

plugins: [..] *Metaprogram_Plugin;

#import "Basic";
#import "Compiler";
#import "Metaprogram_Plugins";
// #import "Hash_Table";
// #import "String";
