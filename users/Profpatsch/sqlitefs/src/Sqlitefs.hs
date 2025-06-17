{-# LANGUAGE QuasiQuotes #-}

module Sqlitefs where

import Builder
import Data.ByteString qualified as B
import Data.ByteString qualified as ByteString
import Data.Error.Tree (errorTreeContext)
import Data.List qualified as List
import Database.SQLite.Simple (Connection, NamedParam ((:=)))
import Database.SQLite.Simple qualified as Sqlite
import Divisive
import Label
import MyLabel
import MyPrelude
import Parse qualified
import System.Exit (exitFailure)
import System.Fuse hiding (ReadOnly, ReadWrite, WriteOnly)
import System.Fuse qualified as Fuse
import System.Posix (ByteCount, DeviceID, FileMode, FileOffset, defaultFileFlags, groupWriteMode, ownerWriteMode)
import System.Posix.Files
  ( groupReadMode,
    otherReadMode,
    ownerReadMode,
  )

-- TODO: reading the content into the state struct seems to be the only way
-- to assert the file is still readable from its fd even if the row is deleted
-- in-between open and read.
type State = T2 "content" ByteString "readWrite" ReadWrite

-- | Depending on whether the file system is mounted read-only or read-write,
-- and if the table is a view or not, we can determine the read/write mode.
data EnvReadOnly = EnvReadOnly | EnvReadWrite

data ReadWrite
  = WriteOnly
  | ReadWrite
  | ReadOnly ReadOnlyReason
  deriving stock (Show, Eq)

data ReadOnlyReason = IsView | ModeRequested
  deriving stock (Show, Eq)

main :: IO ()
main = do
  withSqlite "test.sqlite" $ \conn -> do
    let tableName = "files"

    envReadOnly <-
      Sqlite.queryNamed conn "SELECT name, type FROM sqlite_schema WHERE name = :name" [":name" := (tableName :: Text)] >>= \case
        [] -> do
          putStderrLn [fmt|No table named {tableName} exists, aborting|]
          exitFailure
        ((name, type_) : _ :: [(Text, Text)]) -> do
          -- TODO: also detect here if the columns we want are there
          putStderrLn [fmt|Table "{name}" exists and is a {type_}|]

          -- if type is 'view', we should enforce read-only mode for now
          case type_ of
            "view" -> do
              putStderrLn [fmt|Table "{name}" is a view, mounting read-only|]
              pure EnvReadOnly
            "table" -> do
              putStderrLn [fmt|Table "{name}" is a table, mounting read-write|]
              pure EnvReadWrite
            other -> do
              putStderrLn [fmt|Table "{name}" is of unknown type "{other}", mounting read-only|]
              pure EnvReadOnly

    fuseMain
      defaultFuseOps'
        { fuseGetFileStat = fuseGetFileStat conn envReadOnly,
          fuseOpen = fuseOpen conn envReadOnly,
          fuseRead = fuseRead conn,
          fuseCreateDevice = fuseCreateDevice conn,
          fuseSynchronizeFile = fuseSynchronizeFile conn,
          fuseFlush = fuseFlush conn,
          fuseWrite = fuseWrite conn,
          fuseRemoveLink = fuseRemoveLink conn,
          fuseRelease = fuseRelease conn,
          fuseOpenDirectory = fuseOpenDirectory conn,
          fuseReadDirectory = fuseReadDirectory conn
        }
      defaultExceptionHandler
  where
    fuseGetFileStat :: Connection -> EnvReadOnly -> FilePath -> IO (Either Errno FileStat)
    fuseGetFileStat conn envReadOnly path = do
      putStderrLn $ "fuseGetFileStat: " <> showToText path
      ctx <- getFuseContext
      queryNamedWith
        conn
        "SELECT filecontent FROM files WHERE filename = :path"
        [":path" := (List.stripPrefix "/" path & fromMaybe path)]
        (columnIdx 0 <&> sqlDataToBytestring)
        >>= \case
          [] -> do
            putStderrLn $ "fuseGetFileStat: file not found: " <> showToText path
            pure $ Left eNOENT
          (x : _) -> do
            putStderrLn $ "fuseGetFileStat: file found: " <> showToText path
            -- TODO: use sqlite3_column_bytes to get the size without reading the whole file into a bytestring
            pure $ Right $ fileStat envReadOnly (fromIntegral $ ByteString.length x) RegularFile ctx

    fuseOpen :: Connection -> EnvReadOnly -> FilePath -> OpenMode -> OpenFileFlags -> IO (Either Errno State)
    fuseOpen conn envReadOnly path mode flags = do
      putStderrLn $ "fuseOpen: " <> showToText (path, mode, flags)
      when
        ( flags
            { -- ignore nonBlock
              nonBlock = False
            }
            /= defaultFileFlags
        )
        $ do
          putStderrLn $ "WARN fuseOpen: no open flags supported yet, got: " <> showToText flags

      readWrite <- case envReadOnly of
        EnvReadWrite -> case mode of
          Fuse.ReadOnly -> do
            putStderrLn "fuseOpen: opening file in read-only mode on read-write file system"
            pure $ ReadOnly ModeRequested
          Fuse.WriteOnly -> do
            putStderrLn "fuseOpen: opening file in write-only mode on read-write file system"
            pure WriteOnly
          Fuse.ReadWrite -> do
            putStderrLn "fuseOpen: opening file in read-write mode on read-write file system"
            pure ReadWrite
        EnvReadOnly -> case mode of
          Fuse.ReadOnly -> do
            putStderrLn "fuseOpen: opening file in read-only mode on read-only file system"
            pure $ ReadOnly IsView
          Fuse.WriteOnly -> do
            putStderrLn "fuseOpen: cannot open file in write-only mode on read-only file system"
            pure $ ReadOnly IsView
          Fuse.ReadWrite -> do
            putStderrLn "fuseOpen: cannot open file in read-write mode on read-only file system"
            pure $ ReadOnly IsView

      queryNamedWith
        conn
        "SELECT filecontent FROM files WHERE filename = :path"
        [":path" := (List.stripPrefix "/" path & fromMaybe path)]
        (columnIdx 0 <&> sqlDataToBytestring)
        >>= \case
          [] -> do
            putStderrLn $ "fuseOpen: file not found: " <> showToText path
            pure $ Left eNOENT
          (x : _) -> do
            putStderrLn $ "fuseOpen: file found: " <> showToText path
            pure $ Right $ t2 #content x #readWrite readWrite

    fuseRead :: Connection -> FilePath -> State -> ByteCount -> FileOffset -> IO (Either Errno ByteString)
    fuseRead _ path state byteCount offset = do
      -- TODO: ideally, we’d use the BLOB API here to read only the requested bytes from the file system
      putStderrLn ("fuseRead: " <> showToText (path, byteCount, offset))
      pure $ Right $ B.take (fromIntegral byteCount) $ B.drop (fromIntegral offset) state.content

    fuseCreateDevice :: Connection -> FilePath -> EntryType -> FileMode -> DeviceID -> IO Errno
    fuseCreateDevice conn path entryType mode dev = do
      case entryType of
        RegularFile -> do
          putStderrLn $ "fuseCreateDevice: creating regular file: " <> showToText (path, mode, dev)
          Sqlite.executeNamed
            conn
            "INSERT INTO files (filename, filecontent) VALUES (:path, :content) ON CONFLICT(filename) DO UPDATE SET filecontent = :content"
            [":path" := (List.stripPrefix "/" path & fromMaybe path), ":content" := B.empty]
          pure eOK
        _ -> do
          putStderrLn $ "fuseCreateDevice: cannot create device of type " <> showToText entryType <> " at path: " <> showToText path
          pure eNOSYS

    fuseSynchronizeFile :: Connection -> FilePath -> SyncType -> IO Errno
    fuseSynchronizeFile _conn path _syncType = do
      putStderrLn $ "fuseSynchronizeFile: " <> showToText (path)
      pure eOK

    fuseFlush :: Connection -> FilePath -> State -> IO Errno
    fuseFlush _conn path state = do
      putStderrLn $ "fuseFlush: " <> showToText (path, state)
      pure eOK

    fuseRelease :: Connection -> FilePath -> State -> IO ()
    fuseRelease _conn path state = do
      putStderrLn $ "fuseRelease: " <> showToText (path, state)
      pure ()

    fuseWrite :: Connection -> FilePath -> State -> ByteString -> FileOffset -> IO (Either Errno ByteCount)
    fuseWrite conn path state bs offset = do
      putStderrLn $ "fuseWrite: " <> showToText (path, state, bs, offset)

      case state.readWrite of
        ReadOnly reason -> do
          putStderrLn [fmt|fuseWrite: cannot write to read-only file, reason: {show reason}|]
          pure $ Left eROFS
        WriteOnly -> write
        ReadWrite -> write
      where
        write :: IO (Either Errno ByteCount)
        write = do
          -- putStderrLn $ "fuseWrite: writing " <> showToText (B.length bs) <> " bytes at offset " <> showToText offset

          -- TODO: we are writing the whole file here, instead we should use the  blob API to write only the requested bytes.
          let newContent =
                buildBytes
                  (dt3 #before bytesB #new bytesB #after bytesB)
                  ( t3
                      #before
                      (B.take (fromIntegral offset) state.content)
                      #new
                      bs
                      #after
                      (B.drop (fromIntegral offset) state.content)
                  )

          -- TODO: catch sqlite errors and return appropriate Errno
          Sqlite.executeNamed
            conn
            "INSERT INTO files (filename, filecontent) VALUES (:path, :newContent) ON CONFLICT(filename) DO UPDATE SET filecontent = :newContent"
            [":newContent" := newContent, ":path" := (List.stripPrefix "/" path & fromMaybe path)]

          pure $ Right (fromIntegral $ ByteString.length bs)

    fuseOpenDirectory :: Connection -> FilePath -> IO Errno
    fuseOpenDirectory _conn fp = do
      putStderrLn $ "fuseOpenDirectory: " <> showToText fp
      case fp of
        -- "/" -> return eOK
        _ -> pure eNOENT

    fuseRemoveLink :: Connection -> FilePath -> IO Errno
    fuseRemoveLink _conn path = do
      putStderrLn $ "fuseRemoveLink: " <> showToText path
      Sqlite.executeNamed
        _conn
        "DELETE FROM files WHERE filename = :path"
        [":path" := (List.stripPrefix "/" path & fromMaybe path)]
      pure eOK

    fuseReadDirectory :: Connection -> FilePath -> IO (Either Errno [(FilePath, FileStat)])
    -- fuseReadDirectory "/" = do
    --   putStderrLn "fuseReadDirectory: /"
    --   ctx <- getFuseContext
    --   return $
    --     Right
    --       [ ("a", fileStat 2 RegularFile ctx)
    --       ]
    fuseReadDirectory _conn _ = do
      putStderrLn "fuseReadDirectory: not found"
      pure (Left (eNOENT))

fileStat :: EnvReadOnly -> FileOffset -> EntryType -> FuseContext -> FileStat
fileStat envReadOnly fileSize entryType ctx =
  FileStat
    { statEntryType = entryType,
      statFileMode =
        foldr1
          unionFileModes
          ( case envReadOnly of
              EnvReadWrite -> [ownerReadMode, ownerWriteMode, groupReadMode, groupWriteMode, otherReadMode]
              EnvReadOnly -> [ownerReadMode, groupReadMode, otherReadMode]
          ),
      statLinkCount = 0,
      statFileOwner = fuseCtxUserID ctx,
      statFileGroup = fuseCtxGroupID ctx,
      statSpecialDeviceID = 0,
      statFileSize = fileSize,
      statBlocks = fromIntegral fileSize `div` 512,
      statAccessTime = 0,
      statModificationTime = 0,
      statStatusChangeTime = 0
    }

withSqlite :: String -> (Sqlite.Connection -> IO a) -> IO a
withSqlite fileName inner = Sqlite.withConnection fileName $ \conn -> do
  -- Sqlite.setTrace conn (Just (\msg -> Text.hPutStrLn IO.stderr [fmt|{fileName}: {msg}|]))
  inner conn

queryNamedWith :: Sqlite.Connection -> Sqlite.Query -> [NamedParam] -> Parse.Parse [Sqlite.SQLData] a -> IO [a]
queryNamedWith conn qry params parse = do
  rows <- Sqlite.queryNamed @[Sqlite.SQLData] conn qry params
  Parse.runParse "parse errors" (Parse.multiple parse) rows
    & first (errorTreeContext [fmt|Error parsing query result|])
    & unwrapIOErrorTree

columnIdx :: Natural -> Parse.Parse [Sqlite.SQLData] Sqlite.SQLData
columnIdx idx = Parse.mkParsePushContext [fmt|[column {idx}|] $ \from -> case from List.!? (fromIntegral @_ @Int idx) of
  Nothing -> Left [fmt|Column with index {idx} does not exist (out of bounds)|]
  Just a -> Right a

sqlDataToBytestring :: Sqlite.SQLData -> ByteString
sqlDataToBytestring = \case
  Sqlite.SQLBlob bs -> bs
  Sqlite.SQLText txt -> textToBytesUtf8 txt
  Sqlite.SQLInteger i -> buildBytes int64DecimalB i
  Sqlite.SQLFloat f -> buildBytes doubleDecimalB f
  Sqlite.SQLNull -> B.empty

-- | Empty \/ default versions of the FUSE operations.
defaultFuseOps' :: FuseOperations State
defaultFuseOps' =
  FuseOperations
    { fuseGetFileStat = \path -> do
        putStderrLn $ "fuseGetFileStat not implemented: " <> showToText path
        pure (Left eNOSYS),
      fuseReadSymbolicLink = \path -> do
        putStderrLn $ "fuseReadSymbolicLink not implemented: " <> showToText path
        pure (Left eNOSYS),
      fuseCreateDevice = \path entryType mode dev -> do
        putStderrLn $ "fuseCreateDevice not implemented" <> showToText (path, entryType, mode, dev)
        pure eNOSYS,
      fuseCreateDirectory = \path mode -> do
        putStderrLn $ "fuseCreateDirectory not implemented: " <> showToText (path, mode)
        pure eNOSYS,
      fuseRemoveLink = \path -> do
        putStderrLn $ "fuseRemoveLink not implemented: " <> showToText path
        pure eNOSYS,
      fuseRemoveDirectory = \path -> do
        putStderrLn $ "fuseRemoveDirectory not implemented: " <> showToText path
        pure eNOSYS,
      fuseCreateSymbolicLink = \target linkPath -> do
        putStderrLn $ "fuseCreateSymbolicLink not implemented: " <> showToText (target, linkPath)
        pure eNOSYS,
      fuseRename = \oldPath newPath -> do
        putStderrLn $ "fuseRename not implemented: " <> showToText (oldPath, newPath)
        pure eNOSYS,
      fuseCreateLink = \target linkPath -> do
        putStderrLn $ "fuseCreateLink not implemented: " <> showToText (target, linkPath)
        pure eNOSYS,
      fuseSetFileMode = \path mode -> do
        putStderrLn $ "fuseSetFileMode not implemented: " <> showToText (path, mode)
        pure eNOSYS,
      fuseSetOwnerAndGroup = \path owner group -> do
        putStderrLn $ "fuseSetOwnerAndGroup not implemented: " <> showToText (path, owner, group)
        pure eNOSYS,
      fuseSetFileSize = \path size -> do
        putStderrLn $ "fuseSetFileSize not implemented: " <> showToText (path, size)
        pure eNOSYS,
      fuseSetFileTimes = \path atime mtime -> do
        putStderrLn $ "fuseSetFileTimes not implemented: " <> showToText (path, atime, mtime)
        pure eNOSYS,
      fuseOpen = \path mode flags -> do
        putStderrLn $ "fuseOpen not implemented: " <> showToText (path, mode, flags)
        pure (Left eNOSYS),
      fuseRead = \path state byteCount offset -> do
        putStderrLn $ "fuseRead not implemented: " <> showToText (path, state, byteCount, offset)
        pure (Left eNOSYS),
      fuseWrite = \path state bs offset -> do
        putStderrLn $ "fuseWrite not implemented: " <> showToText (path, state, bs, offset)
        pure (Left eNOSYS),
      fuseGetFileSystemStats = \path -> do
        putStderrLn $ "fuseGetFileSystemStats not implemented: " <> showToText path
        pure (Left eNOSYS),
      fuseFlush = \path state -> do
        putStderrLn $ "fuseFlush not implemented: " <> showToText (path, state)
        pure eOK,
      fuseRelease = \path state -> do
        putStderrLn $ "fuseRelease not implemented: " <> showToText (path, state)
        pure (),
      fuseSynchronizeFile = \path _syncType -> do
        putStderrLn $ "fuseSynchronizeFile not implemented: " <> showToText (path)
        pure eNOSYS,
      fuseOpenDirectory = \path -> do
        putStderrLn $ "fuseOpenDirectory not implemented: " <> showToText path
        pure eNOSYS,
      fuseReadDirectory = \path -> do
        putStderrLn $ "fuseReadDirectory not implemented: " <> showToText path
        pure (Left eNOSYS),
      fuseReleaseDirectory = \path -> do
        putStderrLn $ "fuseReleaseDirectory not implemented: " <> showToText path
        pure eNOSYS,
      fuseSynchronizeDirectory = \path _syncType -> do
        putStderrLn $ "fuseSynchronizeDirectory not implemented: " <> showToText (path)
        pure eNOSYS,
      fuseAccess = \path mode -> do
        putStderrLn $ "fuseAccess not implemented: " <> showToText (path, mode)
        pure eNOSYS,
      fuseInit = do
        putStderrLn "fuseInit not implemented"
        pure (),
      fuseDestroy = do
        putStderrLn "fuseDestroy not implemented"
        pure ()
    }
