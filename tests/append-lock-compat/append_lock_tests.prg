/*
 * append_lock_tests.prg — APPEND FROM / dbAppend lock-behavior comparison
 * DBFCDX (local) vs ADSCDX (OpenADS openads_serverd over the wire).
 * Test-only harness; no RDD/server behavior changed. Credit: Pritpal Bedi.
 *
 * Env:
 *   OADS_WORK       scratch dir (local tables, sources, marker files)
 *   OADS_URI        e.g. tcp://127.0.0.1:6262//abs/path/to/data  (server jail)
 *   OADS_DATADIR    server data dir on THIS filesystem (to drop in files)
 *   OADS_NMAIN      rows in DBF sources      (default 10000)
 *   OADS_NLOOP      rows for per-row cases   (default 5000)
 *   OADS_WATCHER    path of lock_watch binary (optional; C1 mid-flight probe)
 *
 * Output: one RESULT|... line per case on stdout.
 */

#include "ads.ch"

REQUEST DBFCDX
REQUEST ADS, ADSCDX

STATIC s_cWork, s_cData, s_cUri, s_nMain, s_nLoop, s_cWatch, s_cCases

PROCEDURE Main()

   LOCAL aStruct := { { "ID", "N", 10, 0 }, { "NAME", "C", 20, 0 } }
   LOCAL cSrc, cSrcSdf, cSrcCsv, cFull5k, cEmpty
   LOCAL hConn, oTop

   s_cWork := hb_GetEnv( "OADS_WORK" )
   s_cUri  := hb_GetEnv( "OADS_URI" )
   s_cData := hb_GetEnv( "OADS_DATADIR" )
   s_nMain := Val( hb_GetEnv( "OADS_NMAIN" ) )
   s_nLoop := Val( hb_GetEnv( "OADS_NLOOP" ) )
   s_cWatch := hb_GetEnv( "OADS_WATCHER" )
   s_cCases := "," + hb_GetEnv( "OADS_CASES" ) + ","
   IF s_nMain <= 0
      s_nMain := 10000
   ENDIF
   IF s_nLoop <= 0
      s_nLoop := 5000
   ENDIF

   RddSetDefault( "DBFCDX" )
   Set( _SET_DELETED, .F. )
   ErrorBlock( {| oErr | Break( oErr ) } )

   /* --- build sources locally (fast DBFCDX), then mirror into the jail --- */
   cSrc    := s_cWork + "/srcmain.dbf"      /* s_nMain rows */
   cFull5k := s_cWork + "/full5k.dbf"       /* s_nLoop rows */
   cEmpty  := s_cWork + "/empty.dbf"        /* 0 rows template */
   cSrcSdf := s_cWork + "/src.sdf"
   cSrcCsv := s_cWork + "/src.csv"

   BuildDbf( cSrc,    aStruct, s_nMain )
   BuildDbf( cFull5k, aStruct, s_nLoop )
   BuildDbf( cEmpty,  aStruct, 0 )
   BuildSdf( cSrcSdf, s_nLoop )
   BuildCsv( cSrcCsv, s_nLoop )
   /* remote copies for ADSCDX access */
   FCpy( cSrc,    s_cData + "/srcmain.dbf" )
   FCpy( cFull5k, s_cData + "/full5k.dbf" )

   /* --- per-dest cases ----------------------------------------------------
    * C1: APPEND FROM DBFCDX source, dest SHARED
    * C2: same, dest EXCLUSIVE
    * C3: same, dest SHARED with FLock() held
    * C5: s_nLoop x dbAppend()  (default lock)
    * C6: s_nLoop x dbAppend(.F.)
    * C7: RLock per row, no unlock, s_nLoop rows
    * C8a: APPEND FROM ... SDF, dest SHARED
    * C8b: APPEND FROM ... DELIMITED, dest SHARED
    * --------------------------------------------------------------------- */
   IF s_cCases == ",," .OR. "D" $ s_cCases
   ENDIF
   BEGIN SEQUENCE WITH {| e | Break( e ) }
      RunCasesFor( "DBFCDX" )
      RunCasesFor( "ADSCDX" )
   RECOVER USING oTop
      QOut( "TOPLEVEL-ERROR|" + hb_ValToExp( { oTop:description, oTop:operation, oTop:genCode, oTop:subCode, ProcName( 2 ), ProcLine( 2 ) } ) )
   END SEQUENCE

   /* --- C4: cross-source APPEND FROM ---------------------------------------
    * C4a: ADSCDX (remote) source -> DBFCDX dest
    * C4b: ADSCDX (remote) source -> ADSCDX dest (same connection)
    * --------------------------------------------------------------------- */
   RunC4( aStruct )

   QOut( "ALL-CASES-DONE" )
   RETURN

/* ------------------------------------------------------------------------ */

STATIC PROCEDURE RunCasesFor( cRDD )

   LOCAL lAds := ( cRDD == "ADSCDX" )
   LOCAL hConn := 0

   IF lAds
      hConn := ConnOpen()
   ENDIF

   IF WantCase( "C1" ); CaseAppendFrom( cRDD, hConn, "C1", "SHARED" ) ; ENDIF
   IF WantCase( "C2" ); CaseAppendFrom( cRDD, hConn, "C2", "EXCLUSIVE" ) ; ENDIF
   IF WantCase( "C3" ); CaseAppendFrom( cRDD, hConn, "C3", "FLOCK" ) ; ENDIF
   IF WantCase( "C5" ); CaseAppendLoop( cRDD, hConn, "C5", .T. ) ; ENDIF
   IF WantCase( "C6" ); CaseAppendLoop( cRDD, hConn, "C6", .F. ) ; ENDIF
   IF WantCase( "C7" ); CaseRLockWall( cRDD, hConn, "C7" ) ; ENDIF
   IF WantCase( "C8A" ); CaseText( cRDD, hConn, "C8A", "SDF" ) ; ENDIF
   IF WantCase( "C8B" ); CaseText( cRDD, hConn, "C8B", "DELIM" ) ; ENDIF

   IF lAds
      ConnClose( hConn )
   ENDIF
   RETURN

/* ------------------------------------------------------------------------ */

STATIC PROCEDURE CaseAppendFrom( cRDD, hConn, cCase, cMode )

   LOCAL cAlias := "D" + StrTran( cCase, " ", "" )
   LOCAL lShared := ( cMode != "EXCLUSIVE" )
   LOCAL lOk := .T., cErr := "", nGen := 0, nSub := 0, nAE := 0, cAE := "", oErr
   LOCAL nT0, nEl, nRecs := 0, nLeaked := -1, nWatch := -1
   LOCAL lWatch := ( ( cCase == "C1" .OR. cCase == "C3" ) .AND. ! Empty( s_cWatch ) )
   LOCAL cMarkR := s_cWork + "/watch.ready", cMarkD := s_cWork + "/watch.done"
   LOCAL cMarkO := s_cWork + "/watch.out"

   FreshDest( cRDD, hConn, "c1dest.dbf", cAlias, lShared )

   IF cMode == "FLOCK"
      IF ! FLock()
         Emit( cCase, cRDD, cMode, .F., 0, "FLock failed before append", 0, 0, 0, 0, -1, -1 )
         ( cAlias )->( dbCloseArea() )
         RETURN
      ENDIF
   ENDIF

   IF lWatch
      FErase( cMarkR ); FErase( cMarkD ); FErase( cMarkO )
      FWriteStr( cMarkR, cRDD + "|" + DestPath( cRDD, "c1dest.dbf" ) + "|" + ;
                 s_cUri + "|" + cMarkD + "|" + cMarkO )
      __Run( s_cWatch + " " + cMarkR + " >/dev/null 2>&1 &" )
      hb_idleSleep( 1.5 )   /* let the watcher open the table */
   ENDIF

   nT0 := Seconds()
   BEGIN SEQUENCE WITH {| e | Break( e ) }
      SELECT ( cAlias )
      APPEND FROM ( s_cWork + "/srcmain.dbf" ) VIA "DBFCDX"
   RECOVER USING oErr
      lOk := .F.
      cErr := oErr:description
      nGen := oErr:genCode
      nSub := oErr:subCode
      IF cRDD == "ADSCDX"
         nAE := AdsGetLastError( @cAE )
      ENDIF
   END SEQUENCE
   nEl := Seconds() - nT0
   IF nEl < 0
      nEl += 86400
   ENDIF

   nRecs := ( cAlias )->( RecCount() )
   nLeaked := LeakedLocks( cRDD, cAlias, nRecs )

   IF cMode == "FLOCK"
      ( cAlias )->( dbUnlock() )
   ENDIF

   IF lWatch
      ( cAlias )->( dbCommit() )
      FWriteStr( cMarkD, "done" )
      nWatch := WatchWait( cMarkO, 15 )
   ENDIF

   Emit( cCase, cRDD, cMode, lOk, nRecs, cErr, nGen, nSub, nAE, nEl, nLeaked, nWatch )
   ( cAlias )->( dbCloseArea() )
   RETURN

/* ------------------------------------------------------------------------ */

STATIC PROCEDURE CaseAppendLoop( cRDD, hConn, cCase, lLockDefault )

   LOCAL cAlias := "D" + cCase
   LOCAL lOk := .T., cErr := "", nGen := 0, nSub := 0, nAE := 0, cAE := "", oErr
   LOCAL nT0, nEl, i, nDone := 0, nLeaked := -1, nWatch := -1

   FreshDest( cRDD, hConn, Lower( cCase ) + "dest.dbf", cAlias, .T. )

   IF ! Empty( s_cWatch )
      WatchBegin( cRDD, Lower( cCase ) + "dest.dbf" )
   ENDIF
   nT0 := Seconds()
   SELECT ( cAlias )
   BEGIN SEQUENCE WITH {| e | Break( e ) }
      FOR i := 1 TO s_nLoop
         IF lLockDefault
            dbAppend()
         ELSE
            dbAppend( .F. )
         ENDIF
         FieldPut( 1, i )
         FieldPut( 2, "ROW" + hb_ntos( i ) )
         nDone := i
      NEXT
   RECOVER USING oErr
      lOk := .F.
      cErr := oErr:description
      nGen := oErr:genCode
      nSub := oErr:subCode
      IF cRDD == "ADSCDX"
         nAE := AdsGetLastError( @cAE )
      ENDIF
   END SEQUENCE
   nEl := Seconds() - nT0
   IF nEl < 0
      nEl += 86400
   ENDIF

   ( cAlias )->( dbCommit() )
   IF ! Empty( s_cWatch )
      nWatch := WatchEnd()
   ENDIF
   nLeaked := LeakedLocks( cRDD, cAlias, RecCount() )
   Emit( cCase, cRDD, "SHARED", lOk, nDone, cErr, nGen, nSub, nAE, nEl, nLeaked, nWatch )
   ( cAlias )->( dbUnlockAll() )
   ( cAlias )->( dbCloseArea() )
   RETURN

/* ------------------------------------------------------------------------ */

STATIC PROCEDURE CaseRLockWall( cRDD, hConn, cCase )

   LOCAL cAlias := "D" + cCase
   LOCAL lOk := .T., cErr := "", nGen := 0, nSub := 0, nAE := 0, cAE := "", oErr
   LOCAL nT0, nEl, i, nDone := 0, nLeaked := -1, nWatch := -1

   /* dest = full 5000-row table, freshly opened SHARED */
   IF cRDD == "ADSCDX"
      FErase( s_cData + "/c7dest.dbf" )
      FCpy( s_cWork + "/full5k.dbf", s_cData + "/c7dest.dbf" )
      dbUseArea( .T., cRDD, s_cData + "/c7dest.dbf", cAlias, .T., .F., , hConn )
   ELSE
      FErase( s_cWork + "/c7dest.dbf" )
      FCpy( s_cWork + "/full5k.dbf", s_cWork + "/c7dest.dbf" )
      dbUseArea( .T., cRDD, s_cWork + "/c7dest.dbf", cAlias, .T., .F. )
   ENDIF

   IF ! Empty( s_cWatch )
      WatchBegin( cRDD, "c7dest.dbf" )
   ENDIF
   nT0 := Seconds()
   SELECT ( cAlias )
   BEGIN SEQUENCE WITH {| e | Break( e ) }
      FOR i := 1 TO s_nLoop
         IF dbRLock( i )
            nDone := i
         ELSE
            lOk := .F.
            cErr := "dbRLock returned .F."
            EXIT
         ENDIF
      NEXT
   RECOVER USING oErr
      lOk := .F.
      cErr := oErr:description
      nGen := oErr:genCode
      nSub := oErr:subCode
      IF cRDD == "ADSCDX"
         nAE := AdsGetLastError( @cAE )
      ENDIF
   END SEQUENCE
   nEl := Seconds() - nT0
   IF nEl < 0
      nEl += 86400
   ENDIF

   ( cAlias )->( dbCommit() )
   IF ! Empty( s_cWatch )
      nWatch := WatchEnd()
   ENDIF
   nLeaked := LeakedLocks( cRDD, cAlias, RecCount() )
   Emit( cCase, cRDD, "SHARED", lOk, nDone, cErr, nGen, nSub, nAE, nEl, nLeaked, nWatch )
   ( cAlias )->( dbUnlockAll() )
   ( cAlias )->( dbCloseArea() )
   RETURN

/* ------------------------------------------------------------------------ */

STATIC PROCEDURE CaseText( cRDD, hConn, cCase, cKind )

   LOCAL cAlias := "D" + StrTran( cCase, " ", "" )
   LOCAL lOk := .T., cErr := "", nGen := 0, nSub := 0, nAE := 0, cAE := "", oErr
   LOCAL nT0, nEl, nRecs := 0, nLeaked := -1
   LOCAL cSrc := IIf( cKind == "SDF", s_cWork + "/src.sdf", s_cWork + "/src.csv" )

   FreshDest( cRDD, hConn, Lower( cCase ) + "dest.dbf", cAlias, .T. )

   nT0 := Seconds()
   BEGIN SEQUENCE WITH {| e | Break( e ) }
      SELECT ( cAlias )
      IF cKind == "SDF"
         APPEND FROM ( cSrc ) SDF
      ELSE
         APPEND FROM ( cSrc ) DELIMITED
      ENDIF
   RECOVER USING oErr
      lOk := .F.
      cErr := oErr:description
      nGen := oErr:genCode
      nSub := oErr:subCode
      IF cRDD == "ADSCDX"
         nAE := AdsGetLastError( @cAE )
      ENDIF
   END SEQUENCE
   nEl := Seconds() - nT0
   IF nEl < 0
      nEl += 86400
   ENDIF

   nRecs := ( cAlias )->( RecCount() )
   nLeaked := LeakedLocks( cRDD, cAlias, nRecs )
   Emit( cCase, cRDD, "SHARED", lOk, nRecs, cErr, nGen, nSub, nAE, nEl, nLeaked, -1 )
   ( cAlias )->( dbCloseArea() )
   RETURN

/* ------------------------------------------------------------------------ */

STATIC FUNCTION WantCase( cCase )
   RETURN s_cCases == ",," .OR. ( "," + cCase + "," ) $ s_cCases

STATIC PROCEDURE RunC4( aStruct )

   LOCAL hConn, lOk, cErr, nGen, nSub, nAE, cAE, oErr
   LOCAL nT0, nEl, nRecs, nLeaked

   IF ! WantCase( "C4" )
      RETURN
   ENDIF

   /* C4a: remote ADSCDX source -> local DBFCDX dest */
   FErase( s_cWork + "/c4dest.dbf" )
   dbCreate( s_cWork + "/c4dest.dbf", aStruct, "DBFCDX" )
   dbCloseArea()
   dbUseArea( .T., "DBFCDX", s_cWork + "/c4dest.dbf", "C4A", .T., .F. )
   hConn := ConnOpen()
   lOk := .T.; cErr := ""; nGen := 0; nSub := 0; nAE := 0; cAE := ""
   nT0 := Seconds()
   BEGIN SEQUENCE WITH {| e | Break( e ) }
      SELECT C4A
      /* __dbApp( file, fields, for, while, next, rec, rest, rdd, conn, cp ) */
      __dbApp( s_cData + "/srcmain.dbf", NIL, NIL, NIL, NIL, NIL, .F., "ADSCDX", hConn )
   RECOVER USING oErr
      lOk := .F.
      cErr := oErr:description
      nGen := oErr:genCode
      nSub := oErr:subCode
      nAE := AdsGetLastError( @cAE )
   END SEQUENCE
   nEl := Seconds() - nT0
   IF nEl < 0
      nEl += 86400
   ENDIF
   nRecs := C4A->( RecCount() )
   nLeaked := LeakedLocks( "DBFCDX", "C4A", nRecs )
   Emit( "C4A", "DBFCDX<-ADSCDX", "SHARED", lOk, nRecs, cErr, nGen, nSub, nAE, nEl, nLeaked, -1 )
   C4A->( dbCloseArea() )

   /* C4b: remote ADSCDX source -> remote ADSCDX dest, one connection */
   FErase( s_cData + "/c4dest.dbf" )
   FCpy( s_cWork + "/empty.dbf", s_cData + "/c4dest.dbf" )
   dbUseArea( .T., "ADSCDX", s_cData + "/c4dest.dbf", "C4B", .T., .F., , hConn )
   lOk := .T.; cErr := ""; nGen := 0; nSub := 0; nAE := 0; cAE := ""
   nT0 := Seconds()
   BEGIN SEQUENCE WITH {| e | Break( e ) }
      SELECT C4B
      __dbApp( s_cData + "/srcmain.dbf", NIL, NIL, NIL, NIL, NIL, .F., "ADSCDX", hConn )
   RECOVER USING oErr
      lOk := .F.
      cErr := oErr:description
      nGen := oErr:genCode
      nSub := oErr:subCode
      nAE := AdsGetLastError( @cAE )
   END SEQUENCE
   nEl := Seconds() - nT0
   IF nEl < 0
      nEl += 86400
   ENDIF
   nRecs := C4B->( RecCount() )
   nLeaked := LeakedLocks( "ADSCDX", "C4B", nRecs )
   Emit( "C4B", "ADSCDX<-ADSCDX", "SHARED", lOk, nRecs, cErr, nGen, nSub, nAE, nEl, nLeaked, -1 )
   C4B->( dbCloseArea() )
   ConnClose( hConn )
   RETURN

/* ------------------------------------------------------------------------ */

STATIC PROCEDURE FreshDest( cRDD, hConn, cName, cAlias, lShared )

   IF cRDD == "ADSCDX"
      FErase( s_cData + "/" + cName )
      FCpy( s_cWork + "/empty.dbf", s_cData + "/" + cName )
      IF ! dbUseArea( .T., cRDD, s_cData + "/" + cName, cAlias, lShared, .F., , hConn )
         QOut( "FATAL|open failed " + cRDD + " " + cName )
         ErrorLevel( 2 )
         QUIT
      ENDIF
   ELSE
      FErase( s_cWork + "/" + cName )
      FCpy( s_cWork + "/empty.dbf", s_cWork + "/" + cName )
      IF ! dbUseArea( .T., cRDD, s_cWork + "/" + cName, cAlias, lShared, .F. )
         QOut( "FATAL|open failed " + cRDD + " " + cName )
         ErrorLevel( 2 )
         QUIT
      ENDIF
   ENDIF
   RETURN

STATIC PROCEDURE WatchBegin( cRDD, cName )
   LOCAL cMarkR := s_cWork + "/watch.ready", cMarkD := s_cWork + "/watch.done"
   LOCAL cMarkO := s_cWork + "/watch.out"
   FErase( cMarkR ); FErase( cMarkD ); FErase( cMarkO )
   FWriteStr( cMarkR, cRDD + "|" + DestPath( cRDD, cName ) + "|" + ;
              s_cUri + "|" + cMarkD + "|" + cMarkO )
   __Run( s_cWatch + " " + cMarkR + " >/dev/null 2>&1 &" )
   hb_idleSleep( 1.5 )
   RETURN

STATIC FUNCTION WatchEnd()
   FWriteStr( s_cWork + "/watch.done", "done" )
   RETURN WatchWait( s_cWork + "/watch.out", 60 )

STATIC FUNCTION DestPath( cRDD, cName )
   RETURN IIf( cRDD == "ADSCDX", s_cData + "/" + cName, s_cWork + "/" + cName )

/* count rows still locked after the operation (leak check) */
STATIC FUNCTION LeakedLocks( cRDD, cAlias, nRecs )

   LOCAL n := 0, i
   LOCAL nStride := Max( 1, Int( nRecs / 2000 ) ), nSeen := 0

   IF nRecs <= 0
      RETURN 0
   ENDIF
   SELECT ( cAlias )
   IF cRDD == "ADSCDX"
      FOR i := 1 TO nRecs STEP nStride
         nSeen++
         IF AdsIsRecordLocked( i )
            n++
         ENDIF
      NEXT
      n := Round( n * ( nRecs / nSeen ), 0 )
   ELSE
      n := Len( dbRLockList() )
   ENDIF
   RETURN n

STATIC FUNCTION ConnOpen()

   LOCAL hConn := 0

   AdsSetServerType( ADS_REMOTE_SERVER )
   AdsSetFileType( ADS_CDX )
   IF ! AdsConnect60( s_cUri, ADS_REMOTE_SERVER, "", "", 0, @hConn ) .OR. hConn == 0
      QOut( "FATAL|AdsConnect60 failed " + s_cUri )
      ErrorLevel( 2 )
      QUIT
   ENDIF
   RETURN hConn

STATIC PROCEDURE ConnClose( hConn )
   AdsDisconnect( hConn )
   RETURN

/* ------------------------------------------------------------------------ */

STATIC PROCEDURE BuildDbf( cPath, aStruct, nRows )

   LOCAL i
   STATIC s_nAlias := 0
   LOCAL cAlias

   s_nAlias++
   cAlias := "B" + hb_ntos( s_nAlias )
   FErase( cPath )
   dbCreate( cPath, aStruct, "DBFCDX" )
   dbCloseArea()
   dbUseArea( .T., "DBFCDX", cPath, cAlias, .F., .F. )
   SELECT ( cAlias )
   FOR i := 1 TO nRows
      dbAppend()
      FieldPut( 1, i )
      FieldPut( 2, "ROW" + hb_ntos( i ) )
   NEXT
   ( cAlias )->( dbCloseArea() )
   RETURN

STATIC PROCEDURE BuildSdf( cPath, nRows )

   LOCAL h, i, c

   h := FCreate( cPath )
   FOR i := 1 TO nRows
      c := Str( i, 10, 0 ) + PadR( "ROW" + hb_ntos( i ), 20 ) + hb_eol()
      FWrite( h, c )
   NEXT
   FClose( h )
   RETURN

STATIC PROCEDURE BuildCsv( cPath, nRows )

   LOCAL h, i

   h := FCreate( cPath )
   FOR i := 1 TO nRows
      FWrite( h, hb_ntos( i ) + ',"ROW' + hb_ntos( i ) + '"' + hb_eol() )
   NEXT
   FClose( h )
   RETURN

STATIC FUNCTION FWriteStr( cPath, cStr )

   LOCAL h := FCreate( cPath )
   FWrite( h, cStr )
   FClose( h )
   RETURN NIL

STATIC FUNCTION FCpy( cFrom, cTo )
   RETURN hb_vfCopyFile( cFrom, cTo )

STATIC FUNCTION WatchWait( cOut, nMaxSec )

   LOCAL nT0 := Seconds(), c

   DO WHILE Seconds() - nT0 < nMaxSec
      IF hb_vfExists( cOut )
         c := hb_MemoRead( cOut )
         RETURN Val( AllTrim( StrTran( c, "max=", "" ) ) )
      ENDIF
      hb_idleSleep( 0.5 )
   ENDDO
   RETURN -1

STATIC PROCEDURE Emit( cCase, cDest, cMode, lOk, nRecs, cErr, nGen, nSub, nAE, nEl, nLeaked, nWatch )

   LOCAL h, cLine

   cLine := "RESULT|case=" + cCase + ;
         "|dest=" + cDest + ;
         "|mode=" + cMode + ;
         "|ok=" + IIf( lOk, "1", "0" ) + ;
         "|recs=" + hb_ntos( nRecs ) + ;
         "|err=" + StrTran( StrTran( cErr, "|", "/" ), hb_eol(), " " ) + ;
         "|gencode=" + hb_ntos( nGen ) + ;
         "|subcode=" + hb_ntos( nSub ) + ;
         "|aecode=" + hb_ntos( nAE ) + ;
         "|elapsed=" + hb_ntos( Round( nEl, 2 ) ) + ;
         "|leaked=" + hb_ntos( nLeaked ) + ;
         "|watchmax=" + hb_ntos( nWatch )

   QOut( cLine )
   h := IIf( hb_vfExists( s_cWork + "/results.log" ), FOpen( s_cWork + "/results.log", 1 ), FCreate( s_cWork + "/results.log" ) )
   IF h >= 0
      FSeek( h, 0, 2 )
      FWrite( h, cLine + hb_eol() )
      FClose( h )
   ENDIF
   RETURN
