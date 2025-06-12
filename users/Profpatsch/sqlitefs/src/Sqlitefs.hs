{-# LANGUAGE QuasiQuotes #-}

module Sqlitefs where

import Builder
import Data.ByteString qualified as B
import Data.ByteString qualified as ByteString
import Data.Error.Tree (errorTreeContext)
import Data.List qualified as List
import Database.SQLite.Simple (Connection, NamedParam ((:=)))
import Database.SQLite.Simple qualified as Sqlite
import Label
import MyLabel
import MyPrelude
import Parse qualified
import System.Exit (exitFailure)
import System.Fuse
import System.Posix (ByteCount, FileOffset)
import System.Posix.Files
  ( groupExecuteMode,
    groupReadMode,
    otherExecuteMode,
    otherReadMode,
    ownerExecuteMode,
    ownerReadMode,
  )

main :: IO ()
main = do
  withSqlite "test.sqlite" $ \conn -> do
    let tableName = "files"
    Sqlite.execute_
      conn
      "CREATE TABLE IF NOT EXISTS files (filename TEXT PRIMARY KEY, filecontent BLOB)"
    Sqlite.queryNamed conn "SELECT name, type FROM sqlite_schema WHERE name = :name" [":name" := (tableName :: Text)] >>= \case
      [] -> do
        putStderrLn [fmt|No table named {tableName} exists, aborting|]
        exitFailure
      ((name, type_) : _ :: [(Text, Text)]) -> do
        -- TODO: if type is 'view', we should enforce read-only mode for now
        -- TODO: also detect here if the columns we want are there
        putStderrLn [fmt|Table "{name}" exists and is a {type_}|]
    fuseMain
      defaultFuseOps
        { fuseGetFileStat = fuseGetFileStat conn,
          fuseOpen = fuseOpen conn,
          fuseRead = fuseRead conn,
          fuseOpenDirectory = fuseOpenDirectory conn,
          fuseReadDirectory = fuseReadDirectory conn
        }
      defaultExceptionHandler
  where
    fuseGetFileStat :: Connection -> FilePath -> IO (Either Errno FileStat)
    fuseGetFileStat conn path = do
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
            pure $ Right $ fileStat (fromIntegral $ ByteString.length x) RegularFile ctx

    fuseOpen :: Connection -> FilePath -> OpenMode -> OpenFileFlags -> IO (Either Errno State)
    fuseOpen conn path mode flags = do
      putStderrLn $ "fuseOpen: " <> showToText (path, mode, flags)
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
            pure $ Right $ lbl #content x

    fuseRead :: Connection -> FilePath -> State -> ByteCount -> FileOffset -> IO (Either Errno ByteString)
    fuseRead _ path state byteCount offset = do
      -- TODO: ideally, we’d use the BLOB API here to read only the requested bytes from the file system
      putStderrLn ("fuseRead: " <> showToText (path, byteCount, offset))
      pure $ Right $ B.take (fromIntegral byteCount) $ B.drop (fromIntegral offset) state.content

    fuseOpenDirectory :: Connection -> FilePath -> IO Errno
    fuseOpenDirectory _conn fp = do
      putStderrLn $ "fuseOpenDirectory: " <> showToText fp
      case fp of
        -- "/" -> return eOK
        _ -> pure eNOENT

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

fileStat :: FileOffset -> EntryType -> FuseContext -> FileStat
fileStat fileSize entryType ctx =
  FileStat
    { statEntryType = entryType,
      statFileMode =
        foldr1
          unionFileModes
          [ ownerReadMode,
            ownerExecuteMode,
            groupReadMode,
            groupExecuteMode,
            otherReadMode,
            otherExecuteMode
          ],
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

-- TODO: reading the content into the state struct seems to be the only way
-- to assert the file is still readable from its fd even if the row is deleted
-- in-between open and read.
type State = Label "content" ByteString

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
