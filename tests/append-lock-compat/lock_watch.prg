/*
 * lock_watch.prg — second-connection lock sampler for APPEND FROM cases.
 * Opens the destination table through its OWN connection / workarea and
 * probes record locks in round-robin blocks while the appender runs.
 * Writes "max=<n> probes=<k> passes=<p>" to the out file when done.
 * Test-only harness. Credit: Pritpal Bedi.
 *
 * Arg 1: config file with one pipe-delimited line:
 *   RDD|table-path|uri|done-file|out-file
 * (table-path: bare name for ADSCDX under the connect URI, full path for DBFCDX)
 */

#include "ads.ch"

REQUEST DBFCDX
REQUEST ADS, ADSCDX

PROCEDURE Main( cCfg )

   LOCAL aParts, cRDD, cTable, cUri, cDone, cOut
   LOCAL hConn := 0
   LOCAL nMax := 0, nProbes := 0, nPasses := 0, nLast, i, n := 1
   LOCAL nT0, lLocked

   IF cCfg == NIL .OR. ! hb_vfExists( cCfg )
      ErrorLevel( 1 )
      QUIT
   ENDIF

   aParts := hb_ATokens( hb_MemoRead( cCfg ), "|" )
   IF Len( aParts ) < 5
      ErrorLevel( 1 )
      QUIT
   ENDIF
   cRDD   := aParts[ 1 ]
   cTable := aParts[ 2 ]
   cUri   := aParts[ 3 ]
   cDone  := aParts[ 4 ]
   cOut   := aParts[ 5 ]

   IF cRDD == "ADSCDX"
      AdsSetServerType( ADS_REMOTE_SERVER )
      AdsSetFileType( ADS_CDX )
      IF ! AdsConnect60( cUri, ADS_REMOTE_SERVER, "", "", 0, @hConn ) .OR. hConn == 0
         ErrorLevel( 2 )
         QUIT
      ENDIF
      IF ! dbUseArea( .T., "ADSCDX", cTable, "W", .T., .F., , hConn )
         ErrorLevel( 3 )
         QUIT
      ENDIF
   ELSE
      IF ! dbUseArea( .T., "DBFCDX", cTable, "W", .T., .F. )
         ErrorLevel( 3 )
         QUIT
      ENDIF
   ENDIF

   nT0 := Seconds()
   DO WHILE ! hb_vfExists( cDone ) .AND. Seconds() - nT0 < 120
      nLast := W->( RecCount() )
      IF nLast > 0
         lLocked := .F.
         FOR i := n TO Min( n + 63, nLast )
            IF cRDD == "ADSCDX"
               IF AdsIsRecordLocked( i )
                  lLocked := .T.
               ENDIF
            ELSE
               IF dbRLock( i )
                  dbUnlock( i )
               ELSE
                  lLocked := .T.
               ENDIF
            ENDIF
            nProbes++
         NEXT
         /* count locked rows in this block */
         IF lLocked
            nMax := Max( nMax, CountBlock( cRDD, n, Min( n + 63, nLast ) ) )
         ENDIF
         n += 64
         IF n > nLast
            n := 1
            nPasses++
         ENDIF
      ELSE
         hb_idleSleep( 0.05 )
      ENDIF
   ENDDO

   W->( dbCloseArea() )
   IF cRDD == "ADSCDX"
      AdsDisconnect( hConn )
   ENDIF

   FWrite2( cOut, "max=" + hb_ntos( nMax ) + " probes=" + hb_ntos( nProbes ) + ;
            " passes=" + hb_ntos( nPasses ) )
   RETURN

STATIC FUNCTION CountBlock( cRDD, nFrom, nTo )

   LOCAL n := 0, i

   FOR i := nFrom TO nTo
      IF cRDD == "ADSCDX"
         IF AdsIsRecordLocked( i )
            n++
         ENDIF
      ELSE
         IF dbRLock( i )
            dbUnlock( i )
         ELSE
            n++
         ENDIF
      ENDIF
   NEXT
   RETURN n

STATIC PROCEDURE FWrite2( cPath, cStr )

   LOCAL h := FCreate( cPath )
   FWrite( h, cStr )
   FClose( h )
   RETURN
