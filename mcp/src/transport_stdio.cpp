// SPDX-License-Identifier: Apache-2.0 AND BSD-2-Clause
// SPDX-FileCopyrightText: 2026 Daniel Gardiner d/b/a FractalSQLabs
#include "transport_stdio.h"
#include <cstdio>
#include <thread>
#include <atomic>
#include <csignal>
#include <chrono>
#include <vector>
#include <mutex>
#include <string>

namespace fsqlmcp
{
    static std::atomic<bool> g_signalled{ false };
    static void onTermSignal( int ) { g_signalled.store( true ); }

    // Byte-safe bounded line reader: NEVER std::getline(std::cin,...), which
    // narrows int_type->char and can abort a sanitizer build on a single
    // 0x80-0xFF byte.
    static bool readLineBounded( std::string& out, std::size_t maxBytes )
    {
        out.clear();
        int c;
        while( ( c = std::fgetc( stdin ) ) != EOF )
        {
            if( c == '\n' ) return true;
            if( out.size() < maxBytes )
                out.push_back( static_cast<char>( static_cast<unsigned char>( c ) ) );
        }
        return !out.empty();
    }

    // One response, one line, one write. Workers answer concurrently; with separate
    // fputs + fputc calls two responses could interleave on stdout (A, B, '\n', '\n'),
    // gluing two JSON objects onto one line and corrupting the client's framing.
    static void writeLine( const std::string& response )
    {
        static std::mutex outMu;
        std::string line;
        line.reserve( response.size() + 1 );
        line += response;
        line += '\n';
        std::lock_guard<std::mutex> lk( outMu );
        std::fwrite( line.data(), 1, line.size(), stdout );
        std::fflush( stdout );
    }

    int runStdioTransport( JsonRpcServer& server, const StdioConfig& cfg )
    {
#ifndef _WIN32
        // The client that reads this server's output can hang up first; a write to it then raises
        // SIGPIPE, whose default action would end the server without a word.
        std::signal( SIGPIPE, SIG_IGN );
#endif
        std::signal( SIGTERM, onTermSignal );
        std::signal( SIGINT,  onTermSignal );

        std::vector<std::thread> workers;
        std::mutex workersMu;

        constexpr std::size_t kLineMax = 8 * 1024 * 1024;
        std::string line;
        while( !g_signalled.load() && readLineBounded( line, kLineMax ) )
        {
            if( line.find_first_not_of( " \t\r\n\v\f" ) == std::string::npos )
                continue;
            if( server.isShuttingDown() )
                continue;    // new requests rejected inline; EOF/signal path below still drains

            const std::string lineCopy = line;
            std::lock_guard<std::mutex> lk( workersMu );
            try
            {
                workers.emplace_back( [ &server, lineCopy ]
                {
                    auto resp = server.handleLine( lineCopy, "stdio" );
                    if( resp )
                        writeLine( *resp );
                } );
            }
            catch( const std::exception& e )
            {
                // Thread spawn itself failed (resource exhaustion); still answer
                // this line synchronously rather than dropping a request silently.
                logging::exceptionDetail( "stdio_spawn", sanitizeSecrets( e.what() ) );
                if( !server.isShuttingDown() )
                {
                    auto resp = server.handleLine( lineCopy, "stdio" );
                    if( resp )
                        writeLine( *resp );
                }
            }
        }

        // The requests that were read before the input ended are answered
        // before the shutdown begins: a client that writes its last message
        // and then closes its end still gets the replies. The shutdown flag
        // only turns away requests that arrive after it, and no more can
        // arrive here: the input is closed and the loop has ended.
        const auto deadline = std::chrono::steady_clock::now() + std::chrono::milliseconds( cfg.shutdownDrainMs );
        while( server.activeRequestCount() > 0 && std::chrono::steady_clock::now() < deadline )
            std::this_thread::sleep_for( std::chrono::milliseconds( 20 ) );

        for( auto& t : workers ) if( t.joinable() ) t.join();

        server.beginShutdown();
        logging::event( "shutdown_complete", Json{ { "transport", "stdio" } } );
        return 0;
    }
}