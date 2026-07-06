{-# LANGUAGE QuasiQuotes #-}

module MyTools where

import Control.Applicative (some)
import Control.Exception (Exception, IOException, throwIO)
import Control.Exception.Base (try)
import System.IO (isEOF, stdin, stdout, hSetBuffering, BufferMode(..))
import Data.Error.Tree
import Data.List qualified as List
import Data.Text qualified as Text
import Data.Time.Clock (UTCTime, getCurrentTime, diffUTCTime)
import Data.Time.Clock.POSIX (POSIXTime, posixSecondsToUTCTime)
import FieldParser qualified as Field
import GHC.IO.Handle (hClose)
import Label
import MyLabel
import MyPrelude
import Options.Applicative.Builder.Completer (requote)
import Options.Applicative.Simple (simpleOptions)
import Options.Applicative.Simple qualified as Opts
import Options.Applicative.Types qualified as Opts.Types
import Options.Applicative qualified as OptParse
import Parse (Parse, fieldParser, runParse)
import System.Directory qualified as Dir
import System.Environment qualified
import System.FilePath.Posix ((</>))
import System.FilePath.Posix qualified as File
import System.IO.Temp (withSystemTempFile)
import System.Process qualified as Proc
import Tool

copyMain :: IO ()
copyMain = do
  ((), run) <-
    simpleOptions
      "latest"
      "copy"
      "Various ways of copying files"
      (pure ())
      ( do
          Opts.addCommand
            "template"
            "Use the given file as a template and create new file with the given name in the same directory"
            copyAsTemplate
            ( do
                Opts.strArgument (Opts.metavar "FILE" <> Opts.completer completeFile)
                  -- TODO: this is a hack to be able to use the file in the next argument (it leads to the argument not being in the usage message)
                  & thenParser
                    ( \file -> do
                        name <-
                          Opts.strArgument
                            ( Opts.metavar "NAME"
                                <> Opts.completer
                                  ( Opts.listCompleter
                                      [ File.takeFileName file,
                                        File.takeFileName file <> ".bak",
                                        File.takeFileName file <> "_copy"
                                      ]
                                  )
                            )
                        pure (t2 #file file #name name)
                    )
            )
      )
  run

completeFile :: Opts.Completer
completeFile = Opts.mkCompleter $ \word -> do
  isFish <- System.Environment.getEnv "SHELL" <&> ("fish" `List.isInfixOf`)

  if isFish
    then do
      let cmd =
            unwords
              [ "complete",
                "-C",
                -- loool (via the impl of __fish_complete_path), probably extremely buggy
                "\"'' " <> requote word <> "\""
              ]
      Proc.readProcess "fish" ["--private", "--no-config", "-c", cmd] "" <&> lines & try @IOException <&> hush <&> fromMaybe []
    else do
      let cmd = unwords ["compgen", "-A", "file", "--", requote word]
      Proc.readProcess "bash" ["-c", cmd] "" <&> lines & try @IOException <&> hush <&> fromMaybe []

thenParser :: (a -> Opts.Parser b) -> Opts.Parser a -> Opts.Parser b
thenParser f a = Opts.Types.BindP a f

assertMsg :: Bool -> Text -> IO ()
assertMsg b msg = unless b $ exitWithMessage msg

warnMsg :: Bool -> Text -> IO ()
warnMsg b msg = unless b $ putStderrLn [fmt|Warning: {msg}|]

copyAsTemplate ::
  (HasField "file" r FilePath, HasField "name" r FilePath) =>
  r ->
  IO ()
copyAsTemplate opts = do
  canon <- Dir.canonicalizePath opts.file
  isFile <- Dir.doesFileExist canon
  assertMsg isFile $ [fmt|File does not exist or is a directory: {canon}|]
  let dir = File.takeDirectory canon
  let finalPath = dir </> opts.name
  targetExists <- Dir.doesFileExist finalPath
  assertMsg (not targetExists) $ [fmt|Target file already exists: {finalPath}|]
  Dir.copyFile canon finalPath
  putStrLn finalPath

qrCodeMain :: IO ()
qrCodeMain = do
  tools <- readToolsJson (lbl #toolsEnvVar "QR_CODE_TOOLS") $ do
    qrencode <- readTool "qrencode"
    gtkdialog <- readTool "gtkdialog"
    zbarcam <- readTool "zbarcam"
    pure $ t3 #qrencode qrencode #gtkdialog gtkdialog #zbarcam zbarcam

  ((), run) <-
    simpleOptions
      "latest"
      "qr-code"
      "Tooling to show and read QR codes"
      (pure ())
      ( do
          Opts.addCommand
            "show"
            "Show the string given as argument as a QR code"
            ( \qrText -> do
                showQrCode tools qrText
            )
            ( do
                Opts.strArgument (Opts.metavar "QR_TEXT")
            )
          Opts.addCommand
            "read"
            "Read a QR code from camera"
            ( \opts -> do
                readQrCodeFromCamera tools opts
            )
            ( do
                device <- Opts.strOption 
                  ( Opts.long "device"
                    <> Opts.metavar "DEVICE"
                    <> Opts.value "/dev/video1"
                    <> Opts.help "Video device to use (default: /dev/video1)"
                  )
                pure $ lbl #device device
            )
          Opts.addCommand
            "generate"
            "Generate a QR code and save to file"
            ( \opts -> do
                generateQrCode tools opts
            )
            ( do
                qrText <- Opts.strArgument (Opts.metavar "QR_TEXT")
                outputFile <- Opts.strArgument (Opts.metavar "OUTPUT_FILE")
                pure $ t2 #qrText qrText #outputFile outputFile
            )
      )
  run

type QrTools = T3 "qrencode" Tool "gtkdialog" Tool "zbarcam" Tool

showQrCode :: QrTools -> Text -> IO ()
showQrCode tools qrText = do
  withSystemTempFile "qrencode.png" $ \tmpFile tmpHandle -> do
    hClose tmpHandle
    let qrencodeAgs = ["-s", "8", "-o", tmpFile, "-t", "PNG", "--", qrText & textToString]
    Proc.callProcess tools.qrencode.toolPath qrencodeAgs
    putStderrLn [fmt|showing file {tmpFile}|]
    let dialog :: String =
          [fmt|<vbox>
  <pixmap>
    <input file>{tmpFile}</input>
  </pixmap>
</vbox>
|]
    _ <- Proc.readProcess tools.gtkdialog.toolPath ["--stdin"] dialog
    pure ()

readQrCodeFromCamera :: (HasField "device" opts FilePath) => QrTools -> opts -> IO ()
readQrCodeFromCamera tools opts = do
  let zbarcamArgs = ["-Sbinary", "--oneshot", "--raw", opts.device]
  qrContent <- Proc.readProcess tools.zbarcam.toolPath zbarcamArgs ""
  putStrLn $ qrContent & stringToText & Text.strip & textToString

generateQrCode :: (HasField "qrText" opts Text, HasField "outputFile" opts FilePath) => QrTools -> opts -> IO ()
generateQrCode tools opts = do
  let qrencodeArgs = ["-s", "8", "-o", opts.outputFile, "-t", "PNG", "--", opts.qrText & textToString]
  Proc.callProcess tools.qrencode.toolPath qrencodeArgs
  putStrLn opts.outputFile

cameraMain :: IO ()
cameraMain = do
  tools <- readToolsJson (lbl #toolsEnvVar "CAMERA_TOOLS") $ do
    exiftool <- readTool "exiftool"
    pure $ lbl #exiftool exiftool

  ((), run) :: ((), IO ()) <-
    simpleOptions
      "latest"
      "camera"
      "Tooling to deal with the files from my camera"
      (pure ())
      ( do
          Opts.addSubCommands
            "set-creation-date"
            "set the creation date of the given media file(s) in the mtime and exif metadata"
            ( do
                Opts.addCommand
                  "copy-single-file"
                  "Set the creation date of the target file to the creation date of the source file, using exiftool"
                  ( \dat -> do
                      cameraTransferCreationDateMetadata tools dat
                        >>= unwrapIOError
                  )
                  ( do
                      from_cdate <- Opts.strArgument (Opts.metavar "FROM_CDATE" <> Opts.completer completeFile)
                      to_exif <- Opts.strArgument (Opts.metavar "TO_EXIF" <> Opts.completer completeFile)
                      pure $ t2 #from_cdate from_cdate #to_exif to_exif
                  )
                Opts.addCommand
                  "copy-dir"
                  "Given a source directory and a list of target files, copy the creation date into the files of the target directory that have the same filename (case insensitive) as files in the source directory, using exiftool. This is useful for converting a subset of the camera videos via handbrake, which does not copy the creation date into the metadata."
                  ( \dat -> do
                      cameraTransferCreationDateMetadataDir tools dat
                        >>= unwrapIOErrorTree
                  )
                  ( do
                      source_dir <- Opts.strArgument (Opts.metavar "SOURCE_DIR" <> Opts.completer completeFile)
                      to_dir <- some $ Opts.strArgument (Opts.metavar "TARGET_FILES.." <> Opts.completer completeFile)
                      pure $ t2 #source_dir source_dir #to_exif to_dir
                  )
            )
      )
  run

cameraTransferCreationDateMetadataDir :: (HasField "exiftool" dat Tool) => dat -> T2 "source_dir" FilePath "to_exif" [FilePath] -> IO (Either ErrorTree ())
cameraTransferCreationDateMetadataDir tools dat = tryErrorTree $ do
  sourceDir <- Dir.canonicalizePath dat.source_dir
  isSourceDir <- Dir.doesDirectoryExist sourceDir
  assertThrowError isSourceDir $ [fmt|Source directory does not exist: {sourceDir}|]

  -- iterate over the target files, asserting that the source file exists in the source directory, collecting an error tree; if the target file does not exist, we just ignore it (so that the original camera dir can keep all the original videos)

  targetFiles <- dat.to_exif & traverse Dir.canonicalizePath
  targetFiles
    & foldMap
      ( \targetFile -> do
          isTargetFile <- Dir.doesFileExist targetFile
          if isTargetFile
            then pure [targetFile]
            else do
              -- target files are listed by the user, so they are allowed to not exist (we just ignore them)
              putStderrLn [fmt|Warning: Target file does not exist: {targetFile}|]
              pure []
      )
  let fileNameLower fn = fn & File.takeFileName & stringToText & Text.toLower
  sourceDirContents <-
    Dir.listDirectory sourceDir
      <&> map (sourceDir </>)

  sourceDirContents & \case
    IsEmpty -> throwError' "Source directory is empty"
    IsNonEmpty sourceFiles -> do
      -- Check if the target files exist in the source directory, ignoring case
      sourceFiles
        & foldMap
          ( \sourceFile -> do
              let sourceFileName = fileNameLower sourceFile
              targetFiles
                & List.find (\tf -> fileNameLower tf == sourceFileName)
                & \case
                  Nothing -> []
                  Just targetFile -> [t2 #from_cdate sourceFile #to_exif targetFile]
          )
        -- Now we have a list of source files and their matching target files
        & traverse_ (ExceptT . cameraTransferCreationDateMetadata tools)
        & runExceptT
        >>= expectIOError "Error setting creation date for target file"

data MyError = MyError Error
  deriving stock (Show)

instance Exception MyError

data MyErrorTree = MyErrorTree ErrorTree
  deriving stock (Show)

instance Exception MyErrorTree

tryError :: IO a -> IO (Either Error a)
tryError act =
  try @MyError act <&> \case
    Left (MyError msg) -> Left msg
    Right res -> Right res

-- | Catch ErrorTrees, returning an Either type. If a single Error is thrown, catch as well and wrap in ErrorTree.
tryErrorTree :: IO a -> IO (Either ErrorTree a)
tryErrorTree act =
  ( try @MyErrorTree act >>= \case
      Left (MyErrorTree msg) -> pure $ Left msg
      Right res -> pure $ Right res
  )
    & try @MyError
    >>= \case
      Left (MyError msg) -> pure $ Left $ singleError msg
      Right res -> pure res

assertThrowError :: Bool -> Error -> IO ()
assertThrowError b msg = unless b $ throwIO $ MyError msg

assertThrowErrorTree :: Bool -> ErrorTree -> IO ()
assertThrowErrorTree b msg = unless b $ throwIO $ MyErrorTree msg

throwError' :: Error -> IO ()
throwError' msg = throwIO $ MyError msg

throwErrorTree :: ErrorTree -> IO ()
throwErrorTree msg = throwIO $ MyErrorTree msg

{-
 exiftool "-CreateDate="(stat --format='%Y' /run/media/philip/3632-3861/PRIVATE/M4ROOT/CLIP/C0001.MP4 | date --date "@"(stat --format='%Y' /run/media/philip/3632-3861/PRIVATE/M4ROOT/CLIP/C0001.MP4) +"%Y-%m-%d %H:%M:%S") ~/tmp/video/C0001.mp4
 -}
cameraTransferCreationDateMetadata ::
  (HasField "exiftool" dat Tool) =>
  dat ->
  T2 "from_cdate" FilePath "to_exif" FilePath ->
  IO (Either Error ())
cameraTransferCreationDateMetadata tools dat = tryError $ do
  canonFrom <- Dir.canonicalizePath dat.from_cdate
  canonTo <- Dir.canonicalizePath dat.to_exif
  isFromFile <- Dir.doesFileExist canonFrom
  isToFile <- Dir.doesFileExist canonTo
  assertThrowError isFromFile $ [fmt|Source file does not exist: {canonFrom}|]
  assertThrowError isToFile $ [fmt|Target file does not exist: {canonTo}|]

  -- Get the creation date of the source file cdate using stat and date
  creationDate' <- parseProcess (lmap (Text.strip . stringToText) $ Parse.fieldParser Field.decimalNatural) "stat" ["--format=%Y", canonFrom] ""
  creationDate <- Proc.readProcess "date" ["--date=@" <> show creationDate', "+%Y-%m-%d %H:%M:%S"] ""

  -- Set the creation date on the target file
  let args = ["-CreateDate=" <> creationDate, canonTo]
  Proc.callProcess tools.exiftool.toolPath args
  -- also set the mdate of the target file
  Dir.setModificationTime canonTo {- UtcTime from unix timestamp -} $
    posixSecondsToUTCTime $
      fromIntegral @Natural @POSIXTime creationDate'

  putStderrLn [fmt|Set creation date of {canonTo} to {creationDate}|]

parseProcess :: Parse String a -> FilePath -> [String] -> String -> IO a
parseProcess parser cmd args input = do
  output <- Proc.readProcess cmd args input
  Parse.runParse [fmt|Cannot parse output of "{cmd}"|] parser output
    & unwrapIOErrorTree

lineTimerMain :: IO ()
lineTimerMain = do
  () <- OptParse.execParser opts
  -- Set proper buffering modes for line-by-line processing
  hSetBuffering stdin LineBuffering
  hSetBuffering stdout LineBuffering
  lineTimerLoop Nothing
  where
    opts = OptParse.info (OptParse.helper <*> pure ())
      ( OptParse.fullDesc
      <> OptParse.progDesc "Prefix each line from stdin with timing information showing milliseconds since previous line"
      <> OptParse.header "line-timer - time the intervals between lines"
      )

lineTimerLoop :: Maybe (UTCTime, Text) -> IO ()
lineTimerLoop maybeBuffered = do
  eof <- isEOF
  if eof
    then case maybeBuffered of
      Nothing -> pure ()
      Just (_, bufferedLine) -> putStrLn [fmt|0ms | {bufferedLine}|]
    else do
      line <- getLine <&> stringToText
      currentTime <- getCurrentTime
      case maybeBuffered of
        Nothing -> 
          -- First line, just buffer it (don't print yet)
          lineTimerLoop (Just (currentTime, line))
        Just (prevTime, bufferedLine) -> do
          -- Output the buffered line with timing to current line
          let diff = diffUTCTime currentTime prevTime
              ms = round (diff * 1000) :: Integer
          putStrLn [fmt|{ms}ms | {bufferedLine}|]
          lineTimerLoop (Just (currentTime, line))
