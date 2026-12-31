%% @author Marc Worrell <marc@worrell.nl>
%% @copyright 2026 Marc Worrell
%% @doc Remove source archives belonging to retired address releases.
%% @end

%% Copyright 2026 Marc Worrell
%%
%% Licensed under the Apache License, Version 2.0 (the "License");
%% you may not use this file except in compliance with the License.
%% You may obtain a copy of the License at
%%
%%     http://www.apache.org/licenses/LICENSE-2.0
%%
%% Unless required by applicable law or agreed to in writing, software
%% distributed under the License is distributed on an "AS IS" BASIS,
%% WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
%% See the License for the specific language governing permissions and
%% limitations under the License.

-module(address_verify_cleanup).
-moduledoc("
Remove private ZIP and CSV files after their release is deleted. Scheduled
cleanup can safely retry if some files have already been removed.
").
-export([archives/2]).

-spec archives([file:filename_all()], z:context()) -> ok.
archives([], _Context) -> ok;
archives(Files, Context) ->
    Root = unicode:characters_to_binary(m_address_verify:directory(Context)),
    %% Do not unlink a file still referenced by another release.
    Retained = sets:from_list([
        unicode:characters_to_binary(Path)
        || {Paths} <- z_db:q("SELECT files FROM address_verify_release WHERE files IS NOT NULL", Context),
           Path <- Paths
    ]),
    lists:foreach(fun(File) ->
        Path = unicode:characters_to_binary(File),
        case sets:is_element(Path, Retained) of
            true -> ok;
            false -> remove(Path, Root)
        end
    end, Files).

remove(Path, Root) ->
    Prefix = <<Root/binary, "/">>,
    Size = byte_size(Prefix),
    case Path of
        <<Prefix:Size/binary, Relative/binary>> ->
            %% Reject traversal, symlink redirection and non-dataset files.
            Relative = filelib:safe_relative_path(Relative, Root),
            true = lists:member(z_string:to_lower(filename:extension(Path)), [<<".zip">>, <<".csv">>]),
            case file:delete(Path) of
                ok -> ok;
                {error, enoent} -> ok;
                {error, Reason} -> error({archive_delete_failed, Reason})
            end,
            remove_empty_dirs(filename:dirname(Path), Root);
        _ -> error(archive_outside_dataset_directory)
    end.

%% Direct uploads, per-file directories and batch directories are supported.
%% Never recurse into another release or remove the module root.
remove_empty_dirs(Root, Root) -> ok;
remove_empty_dirs(Dir, Root) ->
    case file:del_dir(Dir) of
        ok -> remove_empty_dirs(filename:dirname(Dir), Root);
        _ -> ok
    end.
