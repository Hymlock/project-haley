package com.privateagent.private_agent

import android.content.Context
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import io.flutter.plugin.common.MethodCall
import java.io.File

/** Resolve a shared-volume path only through an actual persisted Android tree grant. */
internal class GrantedFileTree(private val context: Context) {
    private val resolver=context.contentResolver
    private fun tree(path:String,write:Boolean):Uri? {
        val id="primary:"+path
        return resolver.persistedUriPermissions.filter { permission ->
            val uri=permission.uri
            if(!permission.isReadPermission || write && !permission.isWritePermission ||
                uri.authority!="com.android.externalstorage.documents" || !DocumentsContract.isTreeUri(uri)) return@filter false
            val base=DocumentsContract.getTreeDocumentId(uri)
            id==base || id.startsWith(if(base.endsWith(":"))base else base+"/")
        }.maxByOrNull { DocumentsContract.getTreeDocumentId(it.uri).length }?.uri
    }
    fun allows(path:String) = tree(path,false)!=null
    fun run(ws:FileWorkspace,call:MethodCall):Any? {
        val path=ws.relative(ws.path(requireNotNull(call.argument<String>("path"))))
        val write=call.method in setOf("move","mkdir","rename","copy")
        val grant=tree(path,write && call.method!="copy") ?: error("Approve this folder in Android first.")
        fun doc(p:String,g:Uri=grant)=DocumentsContract.buildDocumentUriUsingTree(g,"primary:"+p)
        fun children(p:String):List<Map<String,Any>> {
            ws.tick(0)
            val uri=DocumentsContract.buildChildDocumentsUriUsingTree(grant,"primary:"+p)
            return query(uri,p,true)
        }
        val uri=doc(path)
        return when(call.method){
            "readPresentation" -> HaleyFiles.presentation(path, requireNotNull(resolver.openInputStream(uri)), ws)
            "readReport" -> HaleyFiles.report(path, requireNotNull(resolver.openInputStream(uri)), ws)
            "list" -> children(path)
            "stat" -> query(uri,path,false).single()
            "storage","search" -> {
                val result=mutableListOf<Map<String,Any>>()
                val query=call.argument<String>("query").orEmpty()
                val ext=call.argument<String>("extension").orEmpty()
                val content=if(call.method=="search" && call.argument<Boolean>("contents")==true) {
                    require(query.isNotBlank())
                    HaleyContentSearch(query, ws.tick)
                } else null
                val includeNames=call.argument<Boolean>("includeNames")==true
                var bytes=0L
                var unknown=0
                fun visit(row:Map<String,Any>){
                    ws.tick(0)
                    val here=row.getValue("path").toString()
                    val dir=row["directory"]==true
                    val size=row["size"] as Long? ?: -1L
                    // A provider may leave the size out: unknown, never counted as zero.
                    if(!dir){ if(size>=0) bytes+=size else unknown++ }
                    if(call.method=="search" && result.size<250 && (ext.isEmpty()||here.endsWith("."+ext,true))){
                        val name=row.getValue("name").toString()
                        val nameMatch=(content==null || includeNames) && name.contains(query,true)
                        val matched=nameMatch || content!=null && !dir &&
                            !here.split('/').any { it.startsWith('.') } &&
                            content.matches(File(name).extension,row["mime"].toString(),size,
                                { resolver.openInputStream(doc(here)) },
                                { com.local.haley.agent.reader.HaleyBookText.extract(context, doc(here),
                                    File(name).extension.lowercase(), HaleyContentSearch.characters) })
                        if(matched) result+=row
                    }
                    if(dir)children(here).forEach(::visit)
                }
                visit(query(uri,path,false).single())
                ws.tick(0)
                if(call.method=="storage") mapOf("bytes" to bytes,"unknown" to unknown,"skipped" to 0)
                else content?.result(result, 0) ?: result
            }
            "mkdir" -> {
                val f=File(path)
                check(queryOrEmpty(doc(path)).isEmpty()) {"Destination exists"}
                requireNotNull(DocumentsContract.createDocument(resolver,doc(f.parent.orEmpty()),Document.MIME_TYPE_DIR,f.name))
                path
            }
            "rename","copy","move" -> {
                val to=ws.relative(ws.path(requireNotNull(call.argument<String>("to"))))
                val targetGrant=tree(to,true) ?: error("Approve the destination folder.")
                val source=File(path);val target=File(to)
                check(queryOrEmpty(doc(to,targetGrant)).isEmpty()) {"Destination exists"}
                val made=when(call.method){
                    "rename" -> { require(source.parent==target.parent); DocumentsContract.renameDocument(resolver,uri,target.name) }
                    "copy" -> {require(source.name==target.name); DocumentsContract.copyDocument(resolver,uri,doc(target.parent.orEmpty(),targetGrant))}
                    else -> {require(source.name==target.name); DocumentsContract.moveDocument(resolver,uri,doc(source.parent.orEmpty()),doc(target.parent.orEmpty(),targetGrant))}
                }
                checkNotNull(made) {"Android's document provider declined the operation"}
                DocumentsContract.getDocumentId(made).substringAfter("primary:")
            }
            else -> error("The approved-folder provider does not support this operation here.")
        }
    }
    private fun queryOrEmpty(uri:Uri)=query(uri,"",false)
    private fun query(uri:Uri,path:String,children:Boolean):List<Map<String,Any>> {
        val fields=arrayOf(Document.COLUMN_DISPLAY_NAME,Document.COLUMN_MIME_TYPE,Document.COLUMN_SIZE,Document.COLUMN_LAST_MODIFIED)
        return requireNotNull(resolver.query(uri,fields,null,null,null)).use { cursor ->
            buildList {
                while(cursor.moveToNext()){
                    val name=cursor.getString(0)
                    require(name.isNotEmpty() && '/' !in name && name!=".." && name!=".")
                    val mime=cursor.getString(1).orEmpty()
                    add(mapOf("name" to name,"path" to if(children)listOf(path,name).filter{it.isNotEmpty()}.joinToString("/") else path,
                        "directory" to (mime==Document.MIME_TYPE_DIR),"size" to (if(cursor.isNull(2)) -1L else cursor.getLong(2)),"modified" to cursor.getLong(3),"mime" to mime))
                }
            }
        }
    }
}
