CLASS zcx_tm_fo_local_evt DEFINITION
  PUBLIC INHERITING FROM cx_rap_event_hdlr_error FINAL CREATE PUBLIC.
  PUBLIC SECTION.
    DATA detail TYPE string READ-ONLY.
    METHODS constructor
      IMPORTING iv_detail TYPE string
                previous TYPE REF TO cx_root OPTIONAL.
    METHODS get_text REDEFINITION.
ENDCLASS.

CLASS zcx_tm_fo_local_evt IMPLEMENTATION.
  METHOD constructor ##ADT_SUPPRESS_GENERATION.
    "TEXTID is mandatory in CX_RAP_EVENT_HDLR_ERROR.
    "GET_TEXT below returns our detail text instead of a T100 message.
    super->constructor(
      textid = VALUE #( )
      previous = previous ).
    detail = iv_detail.
  ENDMETHOD.

  METHOD get_text.
    result = detail.
  ENDMETHOD.
ENDCLASS.
